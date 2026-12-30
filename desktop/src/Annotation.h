#pragma once
#include <QColor>
#include <QImage>
#include <QList>
#include <QPainter>
#include <QPointF>
#include <QRectF>

enum class Tool { Region, Pen, Arrow, Rectangle };

/// Coordinates are logical points of the captured display, with the origin at the top left.
struct Annotation {
    Tool tool = Tool::Arrow;
    QList<QPointF> points;
    QColor color = QColor::fromRgbF(0.93f, 0.16f, 0.22f);
    qreal width = 4;

    /// Too small to have been drawn on purpose.
    bool isNegligible() const;
    void draw(QPainter &painter) const;
    bool operator==(const Annotation &) const = default;
};

/// The list of annotations plus undo and redo.
class AnnotationDocument {
public:
    const QList<Annotation> &annotations() const { return current; }
    bool canUndo() const { return !past.isEmpty(); }
    bool canRedo() const { return !future.isEmpty(); }
    void add(const Annotation &a);
    void undo();
    void redo();

private:
    QList<Annotation> current;
    QList<QList<Annotation>> past, future;
};

/// The editor and the exported image share the drawing code, so they always match.
namespace Renderer {
/// Whole pixels, inside the image.
QRect pixelRect(const QRectF &rect, qreal scale, const QSize &image);
/// The capture cropped to `rect`, with annotations, at full resolution.
QImage exportImage(const QImage &base, qreal scale, const QRectF &rect, const QList<Annotation> &annotations);
}
