# Vistazo for Windows and Linux: prototype

A small Qt 6 app to find out whether the capture of Vistazo can feel the same outside macOS: global
shortcut, frozen screen, selection, pen, arrow, rectangle, undo, copy and pin. There is no chat, OCR or history.
The app for macOS does not use any of this.

```sh
cmake -S desktop -B build/desktop -DCMAKE_PREFIX_PATH=/path/to/Qt
cmake --build build/desktop
ctest --test-dir build/desktop --output-on-failure   # overwrites the clipboard
build/desktop/vistazo-desktop --demo picture.png
```

On Linux, install the development files of LayerShellQt (6.6 or later) too. Without them, captures cannot stay on top on Wayland.
The portals also need `io.github.francisco_cor.vistazo.desktop` in `~/.local/share/applications`.

## What was tested

On openSUSE Tumbleweed with Plasma 6.8 on Wayland, and two displays at 125% and 100%: the shortcut, the
capture through the portal, selecting, the arrow, and pinning and moving on top of other apps. Copying was tested in a
nested KWin. On macOS, only the automatic tests.

On Windows 11 24H2, in a virtual machine with one display and the Latin American keyboard, at 100%, 125% and 150%:
Ctrl+Shift+2, selecting, the arrow, copying with the exact pixels, and pinning and moving on top of other apps.
It was built there with MinGW and Qt 6.10.3.

On GNOME 51.2 on Wayland (Fedora 45, in a virtual machine), with one display at 100% and with two at 125% + 100% and
100% + 200%: the shortcut, both permissions, the capture, selecting, and pinning. A pin stays on top of other apps and can be
dragged to the other display. The arrow and the exact pixels of the copy were checked at 100%.

**Not tested yet:** Windows with several displays at different scales, and the workflow in `desktop.yml`, which uses MSVC.
After the changes for GNOME, Windows was tested again, and KDE only in a nested KWin.

A capture that was waiting is given up if the desktop portal closes, and the shortcut is asked for again.

**Known problem on GNOME 51:** if `xdg-desktop-portal` restarts but `xdg-desktop-portal-gnome` does not, GNOME keeps the key for the
old session and the shortcut does nothing, not even after opening the app again. Restarting both, or the session, fixes it.

## What was learnt

- KDE asks once for the shortcut and once for the capture. If the user cancels the shortcut, it does not ask
  again and answers without a key, so the app has to say it.
- Ctrl+Shift+2 did not fire on KDE with the `latam` layout, where Shift+2 is `"`. Ctrl+Shift+D did. The shortcut there is Meta+Shift+V.
- Each layer has to be told its display. Otherwise, all of them open on the same one.
- The portal gives one picture at the largest scale: the display at 100% came as 2400 × 1350 instead of 1920 × 1080.
  To get the exact pixels, KWin has its own interface, `org.kde.KWin.ScreenShot2`, for authorized apps.
- A pinned capture cannot be dragged to another display, because a layer belongs to one.
- The portal decides who a connection is at its first call, and Qt makes one before the app can say its name. GNOME
  then refuses the shortcut with "An app id is required". The app talks to the portal through its own connection.
- GNOME shows the permission to capture only to the app in front. An app in the tray is not, so the first capture is
  refused without asking. A small window asks for it once.
- On GNOME, a Wayland window cannot stay above the others, but an X11 one can. Pins run there in a second process with XWayland,
  and get their picture through a pipe. With a fractional scale, X11 has other coordinates, often double.
- GNOME has no tray without the AppIndicator extension, which Ubuntu includes and Fedora does not. The shortcut works without it.
- GNOME writes the time and the program in the picture of the portal. Exporting to a new picture leaves them out.
- On GNOME the display at the smaller scale is upscaled too, as on KDE.
