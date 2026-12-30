#include "Annotation.h"
#include <QPainterPath>
#include <QPolygonF>
#include <cmath>
#include <numbers>

bool Annotation::isNegligible() const {
    if (points.size() < 2) return true;
    if (tool == Tool::Pen) return false;
    const QPointF d = points.last() - points.first();
    if (tool == Tool::Arrow) return std::hypot(d.x(), d.y()) < 3;
    return std::abs(d.x()) < 3 || std::abs(d.y()) < 3;
}

static QPainterPath smooth(const QList<QPointF> &points) {
    QPainterPath path(points.first());
    for (qsizetype i = 1; i + 1 < points.size(); ++i)
        path.quadTo(points[i], (points[i] + points[i + 1]) / 2);
    path.lineTo(points.last());
    return path;
}

void Annotation::draw(QPainter &p) const {
    if (points.size() < 2) return;
    const QPointF start = points.first(), end = points.last();
    p.save();
    p.setRenderHint(QPainter::Antialiasing);
    p.setPen(QPen(color, width, Qt::SolidLine, Qt::RoundCap, tool == Tool::Rectangle ? Qt::MiterJoin : Qt::RoundJoin));
    p.setBrush(Qt::NoBrush);
    switch (tool) {
    case Tool::Region: break;
    case Tool::Pen: p.drawPath(smooth(points)); break;
    case Tool::Rectangle: p.drawRect(QRectF(start, end).normalized()); break;
    case Tool::Arrow: {
        // Same proportions as Renderer.swift.
        const qreal length = std::hypot(end.x() - start.x(), end.y() - start.y());
        if (length <= 0) break;
        const qreal angle = std::atan2(end.y() - start.y(), end.x() - start.x());
        const qreal head = std::min(8 + width * 3, length);
        p.drawLine(start, end - QPointF(std::cos(angle), std::sin(angle)) * head * 0.8);
        QPolygonF tip{end};
        for (const qreal side : {-1.0, 1.0}) {
            const qreal wing = angle + std::numbers::pi + side * std::numbers::pi / 7;
            tip << end + QPointF(std::cos(wing), std::sin(wing)) * head;
        }
        p.setPen(Qt::NoPen);
        p.setBrush(color);
        p.drawPolygon(tip);
        break;
    }
    }
    p.restore();
}

void AnnotationDocument::add(const Annotation &a) {
    past.append(current);
    future.clear();
    current.append(a);
}
void AnnotationDocument::undo() {
    if (past.isEmpty()) return;
    future.append(current);
    current = past.takeLast();
}
void AnnotationDocument::redo() {
    if (future.isEmpty()) return;
    past.append(current);
    current = future.takeLast();
}

QRect Renderer::pixelRect(const QRectF &rect, qreal scale, const QSize &image) {
    const QRectF r = rect.normalized();
    const QPoint a(qRound(r.left() * scale), qRound(r.top() * scale));
    const QPoint b(qRound(r.right() * scale), qRound(r.bottom() * scale));
    return QRect(a, QSize(b.x() - a.x(), b.y() - a.y())).intersected(QRect(QPoint(), image));
}

QImage Renderer::exportImage(const QImage &base, qreal scale, const QRectF &rect, const QList<Annotation> &annotations) {
    const QRect px = pixelRect(rect, scale, base.size());
    if (px.isEmpty()) return {};
    // A new picture and not a copy, which would keep the texts of the original: GNOME writes the time in them.
    QImage out(px.size(), QImage::Format_ARGB32_Premultiplied);
    out.fill(Qt::transparent);
    QPainter p(&out);
    p.drawImage(QPoint(), base, px);
    p.translate(-px.topLeft());
    p.scale(scale, scale);
    for (const Annotation &a : annotations) a.draw(p);
    p.end();
    return out;
}
