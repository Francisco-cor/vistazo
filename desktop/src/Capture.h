#pragma once
#include <QImage>
#include <QList>
#include <QPointer>
#include <QScreen>
#include <functional>

/// A still of one display, taken before the editor covers it.
struct DisplayCapture {
    QPointer<QScreen> screen;
    QImage image;
    /// Pixels per logical point.
    qreal scale() const { return screen ? qreal(image.width()) / screen->geometry().width() : 1; }
};

namespace Capture {
using Done = std::function<void(QList<DisplayCapture>, QString error)>;
/// Asynchronous because on Wayland the desktop may ask the user first.
void allDisplays(Done done);
/// The desktop portal gives one picture of the whole desktop. This takes the part of one display.
QImage crop(const QImage &desktop, const QRect &virtualGeometry, const QRect &screen);
}
