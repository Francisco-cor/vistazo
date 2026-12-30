#include "Capture.h"
#include <cstdio>
#include "HotKey.h"
#include "Pin.h"
#include "Session.h"
#include <QApplication>
#include <QCommandLineParser>
#include <QFile>
#include <QLabel>
#include <QMenu>
#include <QPainter>
#include <QPointer>
#include <QPushButton>
#include <QSystemTrayIcon>
#include <QTimer>
#include <QVBoxLayout>

static QIcon icon() {
    QPixmap p(64, 64);
    p.fill(Qt::transparent);
    QPainter g(&p);
    g.setRenderHint(QPainter::Antialiasing);
    g.setPen(QPen(QColor("#1f8fff"), 7));
    g.drawRoundedRect(8, 12, 48, 40, 9, 9);
    g.drawEllipse(QPoint(32, 32), 8, 8);
    return p;
}

/// GNOME lets only the app in front ask for the permission to capture, and an app in the tray never is.
/// So the first time this window asks. Its picture is thrown away, because the window is in it.
static void askForPermission() {
    static QPointer<QWidget> window;
    if (window) return window->activateWindow();
    window = new QWidget;
    window->setAttribute(Qt::WA_DeleteOnClose);
    window->setWindowTitle("Vistazo");
    auto *text = new QLabel(QObject::tr("Vistazo needs your permission to capture the screen.\nThe desktop asks only once."));
    auto *button = new QPushButton(QObject::tr("Allow captures"));
    button->setDefault(true);
    auto *column = new QVBoxLayout(window);
    column->setContentsMargins(24, 24, 24, 24);
    column->setSpacing(16);
    column->addWidget(text);
    column->addWidget(button);
    QObject::connect(button, &QPushButton::clicked, window, [text, button] {
        button->setEnabled(false);
        Capture::allDisplays([w = window, text = QPointer(text), button = QPointer(button)](const QList<DisplayCapture> &captures, const QString &) {
            if (!w) return;
            button->setEnabled(true);
            if (captures.isEmpty()) return text->setText(QObject::tr("The desktop did not allow it.\nYou can change it in Settings → Apps → Vistazo."));
            text->setText(QObject::tr("Ready. Capture with the shortcut or from the icon in the top bar."));
            button->setText(QObject::tr("Close"));
            button->disconnect();
            QObject::connect(button, &QPushButton::clicked, w, &QWidget::close);
        });
    });
    window->show();
}

int main(int argc, char **argv) {
    QApplication app(argc, argv);
    app.setApplicationName("Vistazo");
    app.setDesktopFileName("io.github.francisco_cor.vistazo");
    app.setWindowIcon(icon());
    app.setQuitOnLastWindowClosed(false);

    QCommandLineParser options;
    options.addHelpOption();
    options.addOption({"demo", "Open the editor over a picture; no permission needed.", "picture"});
    options.addOption({"capture", "Capture as soon as it opens."});
    QCommandLineOption pinned("pin", "Used by the app itself: float the picture from standard input.", "x,y,w,h,desktop width");
    pinned.setFlags(QCommandLineOption::HiddenFromHelp);
    options.addOption(pinned);
    options.process(app);

    if (options.isSet(pinned)) {
        const QStringList box = options.value(pinned).split(',');
        QFile input;
        QImage picture;
        if (box.size() == 5 && input.open(stdin, QIODevice::ReadOnly)) picture.loadFromData(input.readAll(), "BMP");
        if (picture.isNull() || box[2].toInt() < 1 || box[4].toInt() < 1) return 1;
        // With a fractional scale, GNOME gives X11 a desktop larger than the one of Wayland, often double.
        const qreal k = app.primaryScreen()->virtualSize().width() / box[4].toDouble();
        auto *pin = new Pin(picture, picture.width() / (box[2].toDouble() * k), app.primaryScreen());
        // Qt does not count a tool window as the last one, and the process would stay with the capture.
        QObject::connect(pin, &QObject::destroyed, &app, &QCoreApplication::quit);
        pin->showAt((QPointF(box[0].toInt(), box[1].toInt()) * k).toPoint());
        return app.exec();
    }

    Session session;
    if (options.isSet("demo")) {
        const QImage picture(options.value("demo"));
        if (picture.isNull()) {
            qCritical("Cannot open that picture.");
            return 1;
        }
        app.setQuitOnLastWindowClosed(true);
        QScreen *screen = app.primaryScreen();
        const QSize size = screen->size() * screen->devicePixelRatio();
        session.open({{screen, picture.scaled(size, Qt::KeepAspectRatioByExpanding, Qt::SmoothTransformation).copy(QRect({}, size))}});
        return app.exec();
    }

    QMenu menu;
    menu.addAction(QObject::tr("Capture"), &session, &Session::start);
    menu.addSeparator();
    menu.addAction(QObject::tr("Quit"), &app, &QApplication::quit);
    QSystemTrayIcon tray(icon());
    tray.setContextMenu(&menu);
    tray.show();
    const auto warn = [&](const QString &text) {
        qWarning("%s", qPrintable(text));
        tray.showMessage("Vistazo", text);
    };
    QObject::connect(&session, &Session::failed, &app, warn);
    QObject::connect(&session, &Session::refused, &app, askForPermission);

    HotKey hotKey;
    QObject::connect(&hotKey, &HotKey::activated, &session, &Session::start);
    QObject::connect(&hotKey, &HotKey::failed, &app, warn);
    hotKey.registerCapture();
    if (options.isSet("capture")) QTimer::singleShot(300, &session, &Session::start);
    return app.exec();
}
