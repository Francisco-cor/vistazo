#pragma once
#include "Capture.h"
#include <QObject>
class Overlay;

/// One capture, from freezing the displays until it is copied, pinned or cancelled.
class Session : public QObject {
    Q_OBJECT
public:
    using QObject::QObject;
    ~Session() override;
    /// Freezes every display. Does nothing if a capture is already open.
    void start();
    /// Opens the editor over these pictures.
    void open(const QList<DisplayCapture> &captures);
    const QList<Overlay *> &overlays() const { return windows; }

signals:
    void failed(const QString &reason);
    /// The desktop did not allow it, and it may be because it never asked the user.
    void refused();
    void finished();

private:
    void copy(Overlay *from);
    void pin(Overlay *from);
    void close();
    bool pinThroughX11(const QImage &image, QSize size, QPoint position);
    QList<Overlay *> windows;
    bool isCapturing = false;
};
