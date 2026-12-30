#include "Shell.h"
#include <QGuiApplication>
#include <QScreen>
#include <QWidget>
#include <QWindow>
#ifdef VISTAZO_LAYER_SHELL
#include <LayerShellQt/Window>
#endif

static bool isWayland() { return QGuiApplication::platformName().startsWith("wayland"); }

bool Shell::needsPermission() { return isWayland(); }

bool Shell::pinsNeedX11() { return isWayland() && !hasLayers() && qEnvironmentVariableIsSet("DISPLAY"); }

bool Shell::hasLayers() {
#ifdef VISTAZO_LAYER_SHELL
    // Asking for a layer where there are none leaves the window invisible, so only on desktops known to have them.
    if (!isWayland()) return false;
    const QString desktop = qEnvironmentVariable("XDG_CURRENT_DESKTOP").toLower();
    for (const char *name : {"kde", "sway", "hyprland", "niri", "cosmic", "wlroots"})
        if (desktop.contains(QLatin1String(name))) return true;
#endif
    return false;
}

void Shell::showOverlay(QWidget *w) {
    QScreen *screen = w->screen();
#ifdef VISTAZO_LAYER_SHELL
    if (hasLayers()) {
        w->winId();
        auto *layer = LayerShellQt::Window::get(w->windowHandle());
        // Said to the layer itself. Qt picks the display from the position, which a layer does not have.
        layer->setScreen(screen);
        using L = LayerShellQt::Window;
        layer->setLayer(L::LayerOverlay);
        layer->setAnchors(L::Anchors(L::AnchorTop) | L::AnchorBottom | L::AnchorLeft | L::AnchorRight);
        layer->setExclusiveZone(-1);
        layer->setKeyboardInteractivity(L::KeyboardInteractivityExclusive);
        w->setGeometry(screen->geometry());
        w->show();
        return;
    }
#endif
    w->setGeometry(screen->geometry());
    if (isWayland()) w->showFullScreen(); else w->show();
    w->raise();
    w->activateWindow();
}

bool Shell::showPinned(QWidget *w, QPoint position) {
#ifdef VISTAZO_LAYER_SHELL
    if (hasLayers()) {
        QScreen *screen = w->screen();
        w->move(position);
        w->winId();
        auto *layer = LayerShellQt::Window::get(w->windowHandle());
        // Said to the layer itself. Qt picks the display from the position, which a layer does not have.
        layer->setScreen(screen);
        using L = LayerShellQt::Window;
        layer->setLayer(L::LayerTop);
        layer->setAnchors(L::Anchors(L::AnchorTop) | L::AnchorLeft);
        layer->setExclusiveZone(-1);
        layer->setKeyboardInteractivity(L::KeyboardInteractivityOnDemand);
        movePinned(w, position);
        w->show();
        return true;
    }
#endif
    w->move(position);
    w->show();
    w->raise();
    return !isWayland();
}

void Shell::movePinned(QWidget *w, QPoint position) {
#ifdef VISTAZO_LAYER_SHELL
    if (hasLayers()) {
        // A layer has no position, only margins from the edges of its display.
        const QPoint p = position - w->screen()->geometry().topLeft();
        LayerShellQt::Window::get(w->windowHandle())->setMargins(QMargins(p.x(), p.y(), 0, 0));
        w->windowHandle()->requestUpdate();
        return;
    }
#endif
    w->move(position);
}
