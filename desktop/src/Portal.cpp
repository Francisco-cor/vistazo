#include "Portal.h"
#include <QCoreApplication>
#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusMetaType>
#include <QDBusPendingCallWatcher>
#include <QDBusPendingReply>
#include <QDBusServiceWatcher>
#include <QDebug>
#include <QFile>
#include <QGuiApplication>
#include <QTimer>
#include <QUrl>
#include <QUuid>

static const QString service = QStringLiteral("org.freedesktop.portal.Desktop");
static const QString path = QStringLiteral("/org/freedesktop/portal/desktop");

struct ShortcutEntry {
    QString id;
    QVariantMap properties;
};
Q_DECLARE_METATYPE(ShortcutEntry)
QDBusArgument &operator<<(QDBusArgument &a, const ShortcutEntry &s) {
    a.beginStructure();
    a << s.id << s.properties;
    a.endStructure();
    return a;
}
const QDBusArgument &operator>>(const QDBusArgument &a, ShortcutEntry &s) {
    a.beginStructure();
    a >> s.id >> s.properties;
    a.endStructure();
    return a;
}

// Our own connection. Qt also talks to the portal, and the portal fixes who a connection is at its first
// call: on GNOME that came before our name, and then it refused the shortcuts with "An app id is required".
static QDBusConnection portalBus() {
    static bool isRegistered = false;
    static const QDBusConnection bus = [] {
        auto own = QDBusConnection::connectToBus(QDBusConnection::SessionBus, "vistazo-portal");
        // A portal that restarts knows nobody.
        auto *watcher = new QDBusServiceWatcher(service, own, QDBusServiceWatcher::WatchForUnregistration, qApp);
        QObject::connect(watcher, &QDBusServiceWatcher::serviceUnregistered, qApp, [] { isRegistered = false; });
        return own;
    }();
    if (!isRegistered) {
        isRegistered = true;
        // Outside Flatpak, this is how the desktop knows which app is asking. Old portals do not have it.
        auto hello = QDBusMessage::createMethodCall(service, path, "org.freedesktop.host.portal.Registry", "Register");
        hello.setArguments({QGuiApplication::desktopFileName(), QVariantMap()});
        const auto answer = bus.call(hello, QDBus::Block, 2000);
        if (answer.type() == QDBusMessage::ErrorMessage) qInfo() << "Portal registry:" << answer.errorMessage();
    }
    return bus;
}

static QString token() { return "vistazo_" + QUuid::createUuid().toString(QUuid::Id128); }

void PortalRequest::call(const QString &interface, const QString &method, QVariantList arguments, QVariantMap options, Done done) {
    auto *request = new PortalRequest;
    request->done = std::move(done);
    auto bus = portalBus();
    const QString handle = token();
    options["handle_token"] = handle;
    // Listen before calling, or a fast answer would be lost.
    const QString sender = bus.baseService().mid(1).replace('.', '_');
    bus.connect(service, path + "/request/" + sender + "/" + handle, "org.freedesktop.portal.Request", "Response",
                request, SLOT(response(uint, QVariantMap)));
    // If the portal dies, no answer comes, and the app would wait for this capture forever.
    auto *alive = new QDBusServiceWatcher(service, bus, QDBusServiceWatcher::WatchForUnregistration, request);
    connect(alive, &QDBusServiceWatcher::serviceUnregistered, request, [request] { request->finish(2, {}, QStringLiteral("The desktop portal closed.")); });
    auto message = QDBusMessage::createMethodCall(service, path, interface, method);
    message.setArguments(arguments << options);
    auto *watcher = new QDBusPendingCallWatcher(bus.asyncCall(message), request);
    connect(watcher, &QDBusPendingCallWatcher::finished, request, [request, watcher] {
        if (watcher->isError()) request->finish(2, {}, watcher->error().message());
    });
}

void PortalRequest::response(uint code, const QVariantMap &results) {
    finish(code, results, code == 0 ? QString() : code == 1 ? QStringLiteral("Cancelled.") : QStringLiteral("The desktop refused."));
}

void PortalRequest::finish(uint code, const QVariantMap &results, const QString &error) {
    if (!done) return;
    std::exchange(done, nullptr)(code, results, error);
    deleteLater();
}

void Portal::screenshot(std::function<void(QImage, QString)> done) {
    PortalRequest::call("org.freedesktop.portal.Screenshot", "Screenshot", {QString()}, {{"interactive", false}},
                        [done](uint, const QVariantMap &results, const QString &error) {
        if (!error.isEmpty()) return done({}, error);
        const QString file = QUrl(results["uri"].toString()).toLocalFile();
        const QImage image(file);
        // The portal leaves a picture of the whole desktop on the disk, made only for this call.
        QFile::remove(file);
        done(image, image.isNull() ? QStringLiteral("The desktop gave no picture.") : QString());
    });
}

void PortalShortcut::bind(const QString &shortcut, const QString &description, const QString &trigger) {
    static const QString interface = QStringLiteral("org.freedesktop.portal.GlobalShortcuts");
    qDBusRegisterMetaType<ShortcutEntry>();
    qDBusRegisterMetaType<QList<ShortcutEntry>>();
    id = shortcut;
    auto bus = portalBus();
    if (!watcher) {
        bus.connect(service, path, interface, "Activated", this, SLOT(onActivated(QDBusObjectPath, QString, qulonglong, QVariantMap)));
        // The shortcut goes away with the portal. Asking again also starts it. Only once if it does not last.
        watcher = new QDBusServiceWatcher(service, bus, QDBusServiceWatcher::WatchForUnregistration, this);
        connect(watcher, &QDBusServiceWatcher::serviceUnregistered, this, [this, shortcut, description, trigger] {
            if (sinceBind.isValid() && sinceBind.elapsed() < 10000) return emit failed(tr("The desktop portal closed, and the shortcut with it. Open Vistazo again."));
            QTimer::singleShot(1000, this, [=, this] { bind(shortcut, description, trigger); });
        });
    }
    sinceBind.start();
    PortalRequest::call(interface, "CreateSession", {}, {{"session_handle_token", token()}},
                        [this, description, trigger](uint, const QVariantMap &results, const QString &error) {
        if (!error.isEmpty()) return emit failed(error);
        session = results["session_handle"].toString();
        const QList<ShortcutEntry> list{{id, {{"description", description}, {"preferred_trigger", trigger}}}};
        PortalRequest::call(interface, "BindShortcuts",
                            {QVariant::fromValue(QDBusObjectPath(session)), QVariant::fromValue(list), QString()}, {},
                            [this](uint, const QVariantMap &results, const QString &error) {
            if (!error.isEmpty()) return emit failed(error);
            // KDE remembers a refusal, and then answers without asking again and without a key.
            const auto bound = qdbus_cast<QList<ShortcutEntry>>(results["shortcuts"]);
            for (const ShortcutEntry &s : bound)
                if (s.id == id && !s.properties["trigger_description"].toString().isEmpty()) return;
            emit failed(tr("Vistazo has no shortcut. Choose one in the system's keyboard settings."));
        });
    });
}

void PortalShortcut::onActivated(const QDBusObjectPath &from, const QString &shortcut, qulonglong, const QVariantMap &) {
    if (from.path() == session && shortcut == id) emit activated();
}
