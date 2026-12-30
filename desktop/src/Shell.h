#pragma once
#include <QPoint>
class QWidget;

/// Putting windows above the others, which each system does in its own way.
namespace Shell {
/// Wayland with layer-shell: KDE and wlroots, not GNOME.
bool hasLayers();
/// Only Wayland asks the user before a capture; the other systems fail for other reasons.
bool needsPermission();
/// GNOME: Wayland windows cannot stay above the others, but those of X11 can.
bool pinsNeedX11();
/// Cover the whole display of `window`, with the keyboard.
void showOverlay(QWidget *window);
/// Float above other apps. Returns false where the system does not let an app do it.
bool showPinned(QWidget *window, QPoint position);
void movePinned(QWidget *window, QPoint position);
}
