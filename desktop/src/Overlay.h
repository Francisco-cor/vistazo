#pragma once
#include "Annotation.h"
#include "Capture.h"
#include <QWidget>
#include <optional>
class QButtonGroup;

/// The frozen screen of one display, with the selection and the drawings on it.
class Overlay : public QWidget {
    Q_OBJECT
public:
    explicit Overlay(DisplayCapture capture);

    QRectF selection() const { return region; }
    const AnnotationDocument &document() const { return drawings; }
    void setTool(Tool tool);
    void clearSelection();
    QImage result() const;

signals:
    void selectionStarted();
    void cancelled();
    void copyRequested();
    void pinRequested();

protected:
    void paintEvent(QPaintEvent *) override;
    void mousePressEvent(QMouseEvent *) override;
    void mouseMoveEvent(QMouseEvent *) override;
    void mouseReleaseEvent(QMouseEvent *) override;
    void mouseDoubleClickEvent(QMouseEvent *) override;
    void keyPressEvent(QKeyEvent *) override;

private:
    void placeBar();
    DisplayCapture capture;
    QRectF region;
    AnnotationDocument drawings;
    std::optional<Annotation> draft;
    std::optional<QPointF> anchor;
    bool keepsArea = false;
    Tool tool = Tool::Region;
    QWidget *bar;
    QButtonGroup *tools;
};
