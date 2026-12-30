#include "HotKey.h"
#include <QCoreApplication>
#include <QGuiApplication>
#ifdef Q_OS_WIN
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#endif
#ifdef Q_OS_LINUX
#include "Portal.h"
#endif

static constexpr int captureID = 1;

HotKey::HotKey(QObject *parent) : QObject(parent) { qApp->installNativeEventFilter(this); }

HotKey::~HotKey() {
    if (qApp) qApp->removeNativeEventFilter(this);
#ifdef Q_OS_WIN
    if (registered) UnregisterHotKey(nullptr, captureID);
#endif
}

void HotKey::registerCapture() {
#if defined(Q_OS_WIN)
    registered = RegisterHotKey(nullptr, captureID, MOD_CONTROL | MOD_SHIFT | MOD_NOREPEAT, '2');
    if (!registered) emit failed(tr("Another app uses Ctrl+Shift+2."));
#elif defined(Q_OS_LINUX)
    if (!QGuiApplication::platformName().startsWith("wayland")) return emit failed(tr("Global shortcuts need Wayland in this prototype."));
    auto *portal = new PortalShortcut(this);
    connect(portal, &PortalShortcut::activated, this, &HotKey::activated);
    connect(portal, &PortalShortcut::failed, this, &HotKey::failed);
    // A letter: with Shift, KDE sees the symbol of a digit, which depends on the layout (2 is " in Spanish).
    portal->bind("capture", tr("Capture the screen"), "LOGO+SHIFT+v");
#else
    emit failed(tr("There are no global shortcuts on this system."));
#endif
}

bool HotKey::nativeEventFilter(const QByteArray &, void *message, qintptr *) {
#ifdef Q_OS_WIN
    const auto *m = static_cast<MSG *>(message);
    if (m->message == WM_HOTKEY && m->wParam == captureID) {
        emit activated();
        return true;
    }
#else
    Q_UNUSED(message)
#endif
    return false;
}
