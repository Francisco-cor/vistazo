#pragma once
#include <QDBusObjectPath>
#include <QElapsedTimer>
#include <QImage>
#include <QObject>
#include <QVariantMap>
#include <functional>
class QDBusServiceWatcher;

/// XDG desktop portal: how a Wayland app takes a capture and registers a global shortcut.
namespace Portal {
void screenshot(std::function<void(QImage, QString error)> done);
}

/// One portal call. The answer arrives later, as a signal on an object of its own.
class PortalRequest : public QObject {
    Q_OBJECT
public:
    using Done = std::function<void(uint code, QVariantMap results, QString error)>;
    /// `options` receives the token. `arguments` go before it.
    static void call(const QString &interface, const QString &method, QVariantList arguments, QVariantMap options, Done done);

private slots:
    void response(uint code, const QVariantMap &results);

private:
    void finish(uint code, const QVariantMap &results, const QString &error);
    Done done;
};

class PortalShortcut : public QObject {
    Q_OBJECT
public:
    using QObject::QObject;
    void bind(const QString &id, const QString &description, const QString &trigger);

signals:
    void activated();
    void failed(const QString &reason);

private slots:
    void onActivated(const QDBusObjectPath &session, const QString &id, qulonglong time, const QVariantMap &options);

private:
    QString session, id;
    QDBusServiceWatcher *watcher = nullptr;
    QElapsedTimer sinceBind;
};
