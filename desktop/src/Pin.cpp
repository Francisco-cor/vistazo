#include "Pin.h"
#include "Shell.h"
#include <QClipboard>
#include <QGuiApplication>
#include <QKeyEvent>
#include <QMouseEvent>
#include <QPainter>
#include <QWheelEvent>
#include <QWindow>

Pin::Pin(const QImage &i, qreal scale, QScreen *screen)
    : QWidget(nullptr, Qt::FramelessWindowHint | Qt::WindowStaysOnTopHint | Qt::Tool), image(i) {
    setScreen(screen);
    setAttribute(Qt::WA_DeleteOnClose);
    setAttribute(Qt::WA_TranslucentBackground);
    // macOS hides tool windows when the app is not active.
    setAttribute(Qt::WA_MacAlwaysShowToolWindow);
    setWindowTitle(tr("Pinned capture"));
    setFixedSize((QSizeF(image.size()) / scale).toSize().expandedTo({24, 24}));
}

bool Pin::showAt(QPoint p) {
    position = p;
    return Shell::showPinned(this, p);
}

void Pin::paintEvent(QPaintEvent *) {
    QPainter p(this);
    p.setOpacity(opacity);
    p.setRenderHint(QPainter::SmoothPixmapTransform);
    p.drawImage(QRectF(rect()), image);
    p.setPen(QColor("#1f8fff"));
    p.drawRect(rect().adjusted(0, 0, -1, -1));
}

void Pin::mousePressEvent(QMouseEvent *e) {
    if (e->button() != Qt::LeftButton) return;
    // On Wayland only the desktop can move a normal window.
    if (QGuiApplication::platformName().startsWith("wayland") && !Shell::hasLayers()) windowHandle()->startSystemMove();
    else grab = e->position().toPoint();
}
void Pin::mouseMoveEvent(QMouseEvent *e) {
    if (!grab) return;
    position += e->position().toPoint() - *grab;
    Shell::movePinned(this, position);
}
void Pin::mouseReleaseEvent(QMouseEvent *) { grab.reset(); }

void Pin::wheelEvent(QWheelEvent *e) {
    opacity = std::clamp(opacity + (e->angleDelta().y() > 0 ? 0.05 : -0.05), 0.2, 1.0);
    update();
}

void Pin::keyPressEvent(QKeyEvent *e) {
    if (e->key() == Qt::Key_Escape) close();
    else if (e->matches(QKeySequence::Copy)) QGuiApplication::clipboard()->setImage(image);
    else QWidget::keyPressEvent(e);
}
