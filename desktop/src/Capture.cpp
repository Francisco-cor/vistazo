#include "Capture.h"
#include <QDebug>
#include <QGuiApplication>
#include <QPixmap>
#ifdef Q_OS_LINUX
#include "Portal.h"
#endif

QImage Capture::crop(const QImage &desktop, const QRect &all, const QRect &screen) {
    const qreal x = qreal(desktop.width()) / all.width(), y = qreal(desktop.height()) / all.height();
    const QPoint a(qRound((screen.x() - all.x()) * x), qRound((screen.y() - all.y()) * y));
    const QPoint b(qRound((screen.x() - all.x() + screen.width()) * x), qRound((screen.y() - all.y() + screen.height()) * y));
    return desktop.copy(QRect(a, QSize(b.x() - a.x(), b.y() - a.y())));
}

void Capture::allDisplays(Done done) {
#ifdef Q_OS_LINUX
    if (QGuiApplication::platformName().startsWith("wayland")) {
        Portal::screenshot([done](const QImage &desktop, const QString &error) {
            QList<DisplayCapture> out;
            if (!desktop.isNull()) {
                const QRect all = QGuiApplication::primaryScreen()->virtualGeometry();
                for (QScreen *s : QGuiApplication::screens()) {
                    out.append({s, crop(desktop, all, s->geometry())});
                    qInfo() << "Captured" << s->name() << s->geometry() << "at" << s->devicePixelRatio() << "as" << out.last().image.size();
                }
            }
            done(out, error);
        });
        return;
    }
#endif
    QList<DisplayCapture> out;
    for (QScreen *s : QGuiApplication::screens()) {
        QImage image = s->grabWindow(0).toImage();
        if (image.isNull()) return done({}, QStringLiteral("The system did not allow the capture."));
        image.setDevicePixelRatio(1);
        out.append({s, image});
    }
    done(out, {});
}
