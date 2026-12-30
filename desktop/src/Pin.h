#pragma once
#include <QImage>
#include <QWidget>
#include <optional>

/// An annotated capture that floats above other windows. Drag to move, wheel for opacity, Esc to close.
class Pin : public QWidget {
    Q_OBJECT
public:
    Pin(const QImage &image, qreal scale, QScreen *screen);
    /// Returns whether the system keeps it above other apps.
    bool showAt(QPoint position);

protected:
    void paintEvent(QPaintEvent *) override;
    void mousePressEvent(QMouseEvent *) override;
    void mouseMoveEvent(QMouseEvent *) override;
    void mouseReleaseEvent(QMouseEvent *) override;
    void wheelEvent(QWheelEvent *) override;
    void keyPressEvent(QKeyEvent *) override;

private:
    QImage image;
    QPoint position;
    std::optional<QPoint> grab;
    qreal opacity = 1;
};
