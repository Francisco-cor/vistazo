#include "Session.h"
#include "Overlay.h"
#include "Pin.h"
#include "Shell.h"
#include <QBuffer>
#include <QClipboard>
#include <QCoreApplication>
#include <QCursor>
#include <QGuiApplication>
#include <QPointer>
#include <QProcess>

Session::~Session() { qDeleteAll(windows); }

void Session::start() {
    if (isCapturing || !windows.isEmpty()) return;
    isCapturing = true;
    Capture::allDisplays([this](const QList<DisplayCapture> &captures, const QString &error) {
        isCapturing = false;
        if (captures.isEmpty()) return Shell::needsPermission() ? emit refused() : emit failed(error);
        open(captures);
    });
}

void Session::open(const QList<DisplayCapture> &captures) {
    if (!windows.isEmpty()) return;
    Overlay *underPointer = nullptr;
    for (const DisplayCapture &c : captures) {
        if (!c.screen || c.image.isNull()) continue;
        auto *o = new Overlay(c);
        windows.append(o);
        connect(o, &Overlay::selectionStarted, this, [this, o] {
            for (Overlay *other : windows) if (other != o) other->clearSelection();
        });
        connect(o, &Overlay::cancelled, this, &Session::close);
        connect(o, &Overlay::copyRequested, this, [this, o] { copy(o); });
        connect(o, &Overlay::pinRequested, this, [this, o] { pin(o); });
        Shell::showOverlay(o);
        if (c.screen->geometry().contains(QCursor::pos())) underPointer = o;
    }
    if (underPointer) underPointer->activateWindow();
}

void Session::copy(Overlay *from) {
    const QImage image = from->result();
    if (image.isNull()) return;
    // Before closing: on Wayland only the focused app can write to the clipboard.
    QGuiApplication::clipboard()->setImage(image);
    close();
}

void Session::pin(Overlay *from) {
    const QImage image = from->result();
    if (image.isNull()) return;
    const QRectF area = from->selection();
    QScreen *screen = from->screen();
    const QPoint position = screen->geometry().topLeft() + area.topLeft().toPoint();
    close();
    if (Shell::pinsNeedX11() && pinThroughX11(image, area.size().toSize(), screen, position)) return;
    pinHere(image, image.width() / area.width(), screen, position);
}

void Session::pinHere(const QImage &image, qreal scale, QScreen *screen, QPoint position) {
    auto *pin = new Pin(image, scale, screen);
    if (!pin->showAt(position)) emit failed(tr("This desktop does not let apps stay on top. Use “Always on Top” in the window's menu."));
}

/// Another process of this app, because one process cannot use both systems. It ends with this one.
bool Session::pinThroughX11(const QImage &image, QSize size, QScreen *screen, QPoint position) {
    QByteArray data;
    QBuffer buffer(&data);
    buffer.open(QIODevice::WriteOnly);
    // Not PNG: it only goes through a pipe, and compressing a 4K capture took 0.4 s.
    if (!image.save(&buffer, "BMP")) return false;
    auto *child = new QProcess(this);
    child->setProcessChannelMode(QProcess::ForwardedChannels);
    connect(child, &QProcess::finished, this, [this, child, image, size, screen = QPointer(screen), position](int code, QProcess::ExitStatus status) {
        child->deleteLater();
        // Without XWayland, better a normal window than a lost capture.
        if (code == 0 && status == QProcess::NormalExit) return;
        pinHere(image, qreal(image.width()) / size.width(), screen ? screen.data() : QGuiApplication::primaryScreen(), position);
    });
    // The sizes that it gets are already the real ones of X11.
    auto environment = QProcessEnvironment::systemEnvironment();
    environment.insert("QT_ENABLE_HIGHDPI_SCALING", "0");
    child->setProcessEnvironment(environment);
    child->start(QCoreApplication::applicationFilePath(),
                 {"-platform", "xcb", "--pin", QString("%1,%2,%3,%4,%5").arg(position.x()).arg(position.y()).arg(size.width()).arg(size.height())
                                                   .arg(QGuiApplication::primaryScreen()->virtualSize().width())});
    if (!child->waitForStarted(2000)) {
        child->deleteLater();
        return false;
    }
    // Through the pipe, so that the capture is never on the disk.
    child->write(data);
    child->closeWriteChannel();
    return true;
}

void Session::close() {
    // Not deleted now: this runs inside an event of one of them.
    for (Overlay *o : std::exchange(windows, {})) {
        o->hide();
        o->deleteLater();
    }
    emit finished();
}
