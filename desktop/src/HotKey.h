#pragma once
#include <QAbstractNativeEventFilter>
#include <QObject>

/// Starts a capture from any app: Ctrl+Shift+2 on Windows, Meta+Shift+V on Wayland, where the user can change it.
class HotKey : public QObject, public QAbstractNativeEventFilter {
    Q_OBJECT
public:
    explicit HotKey(QObject *parent = nullptr);
    ~HotKey() override;
    void registerCapture();
    bool nativeEventFilter(const QByteArray &type, void *message, qintptr *result) override;

signals:
    void activated();
    void failed(const QString &reason);

private:
    bool registered = false;
};
