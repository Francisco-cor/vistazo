#include "HotKey.h"
#include "Overlay.h"
#include "Pin.h"
#include "Session.h"
#include "Shell.h"
#include <QApplication>
#include <QClipboard>
#include <QSignalSpy>
#include <QTest>
#ifdef Q_OS_WIN
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#endif

class Tests : public QObject {
    Q_OBJECT

    static void drag(QWidget *w, QPoint a, QPoint b) {
        QTest::mousePress(w, Qt::LeftButton, {}, a);
        QTest::mouseMove(w, (a + b) / 2);
        QTest::mouseMove(w, b);
        QTest::mouseRelease(w, Qt::LeftButton, {}, b);
    }
    static QImage white(QSize size) {
        QImage i(size, QImage::Format_RGB32);
        i.fill(Qt::white);
        return i;
    }

private slots:
    void exportHasNoTexts() {
        QImage base(40, 30, QImage::Format_RGB32);
        base.fill(Qt::red);
        base.setText("Creation Time", "now");
        const QImage out = Renderer::exportImage(base, 1, {5, 5, 20, 10}, {});
        QCOMPARE(out.size(), QSize(20, 10));
        QCOMPARE(out.pixelColor(0, 0), QColor(Qt::red));
        QVERIFY(out.textKeys().isEmpty());
    }

    void pixelsAreWholeAndInside() {
        QCOMPARE(Renderer::pixelRect({10, 10, 100, 50}, 1.25, {1000, 1000}), QRect(13, 13, 125, 62));
        QCOMPARE(Renderer::pixelRect({-5, -5, 20, 20}, 2, {1000, 1000}), QRect(0, 0, 30, 30));
        // Neighbours share an edge at any scale, without a gap or an overlap.
        for (const qreal scale : {1.0, 1.25, 1.5, 1.75, 2.0}) {
            const QRect a = Renderer::pixelRect({0, 0, 33, 10}, scale, {500, 500}), b = Renderer::pixelRect({33, 0, 33, 10}, scale, {500, 500});
            QCOMPARE(a.x() + a.width(), b.x());
        }
    }

    void portalPictureIsSplitByDisplay() {
        // A display on the left at negative coordinates, and a picture at twice the points.
        QImage desktop(400, 100, QImage::Format_RGB32);
        desktop.fill(Qt::red);
        for (int y = 0; y < 100; ++y) for (int x = 200; x < 400; ++x) desktop.setPixelColor(x, y, Qt::blue);
        const QRect all(-100, 0, 200, 50);
        const QImage left = Capture::crop(desktop, all, {-100, 0, 100, 50}), right = Capture::crop(desktop, all, {0, 0, 100, 50});
        QCOMPARE(left.size(), QSize(200, 100));
        QCOMPARE(left.pixelColor(199, 50), QColor(Qt::red));
        QCOMPARE(right.pixelColor(0, 50), QColor(Qt::blue));
    }

    void undoAndRedo() {
        AnnotationDocument d;
        d.add({Tool::Arrow, {{0, 0}, {10, 10}}});
        d.add({Tool::Pen, {{0, 0}, {10, 10}}});
        d.undo();
        QCOMPARE(d.annotations().size(), 1);
        d.redo();
        QCOMPARE(d.annotations().size(), 2);
        d.undo();
        d.add({Tool::Rectangle, {{0, 0}, {10, 10}}});
        QVERIFY(!d.canRedo());
    }

    void selectDrawAndCopy() {
        QScreen *screen = QGuiApplication::primaryScreen();
        // 1.5 pixels per point, whatever this display has.
        Session session;
        session.open({{screen, white(screen->size() * 1.5)}});
        QCOMPARE(session.overlays().size(), 1);
        Overlay *o = session.overlays().first();
        QVERIFY(QTest::qWaitForWindowExposed(o));
        QCOMPARE(o->size(), screen->size());
        drag(o, {100, 100}, {300, 200});
        QCOMPARE(o->selection(), QRectF(100, 100, 200, 100));
        o->setTool(Tool::Arrow);
        drag(o, {120, 150}, {280, 150});
        QCOMPARE(o->document().annotations().size(), 1);
        QTest::keyClick(o, Qt::Key_Return);
        QVERIFY(session.overlays().isEmpty());
        const QImage copied = QGuiApplication::clipboard()->image();
        QCOMPARE(copied.size(), QSize(300, 150));
        QVERIFY(copied.pixelColor(150, 75).red() > 200 && copied.pixelColor(150, 75).green() < 80);
        QCOMPARE(copied.pixelColor(5, 5), QColor(Qt::white));
    }

    void pinFloats() {
        // On GNOME a pin is another process of the app, and this program is not the app. Test the window itself.
        if (Shell::pinsNeedX11()) qunsetenv("DISPLAY");
        QScreen *screen = QGuiApplication::primaryScreen();
        Session session;
        session.open({{screen, white(screen->size() * 2)}});
        Overlay *o = session.overlays().first();
        QVERIFY(QTest::qWaitForWindowExposed(o));
        drag(o, {100, 100}, {300, 200});
        QTest::keyClick(o, Qt::Key_P, Qt::ControlModifier);
        Pin *pin = nullptr;
        for (QWidget *w : QApplication::topLevelWidgets()) if (auto *p = qobject_cast<Pin *>(w)) pin = p;
        QVERIFY(pin);
        QVERIFY(QTest::qWaitForWindowExposed(pin));
        QCOMPARE(pin->size(), QSize(200, 100));
        QVERIFY(pin->windowFlags() & Qt::WindowStaysOnTopHint);
#ifdef Q_OS_WIN
        QVERIFY(GetWindowLongPtr(HWND(pin->winId()), GWL_EXSTYLE) & WS_EX_TOPMOST);
#endif
        pin->close();
    }

    void clicksInsideTheArea() {
        QScreen *screen = QGuiApplication::primaryScreen();
        Session session;
        session.open({{screen, white(screen->size())}});
        Overlay *o = session.overlays().first();
        QVERIFY(QTest::qWaitForWindowExposed(o));
        drag(o, {100, 100}, {300, 200});
        QTest::mouseClick(o, Qt::LeftButton, {}, {200, 150});
        QCOMPARE(o->selection(), QRectF(100, 100, 200, 100));
        drag(o, {150, 120}, {250, 180});
        QCOMPARE(o->selection(), QRectF(150, 120, 100, 60));
        QSignalSpy copied(o, &Overlay::copyRequested);
        QTest::mouseDClick(o, Qt::LeftButton, {}, {200, 150});
        QCOMPARE(copied.count(), 1);
    }

    void escapeCancels() {
        QScreen *screen = QGuiApplication::primaryScreen();
        Session session;
        QSignalSpy finished(&session, &Session::finished);
        session.open({{screen, white(screen->size())}});
        QTest::keyClick(session.overlays().first(), Qt::Key_Escape);
        QCOMPARE(finished.count(), 1);
        QVERIFY(session.overlays().isEmpty());
    }

#ifdef Q_OS_WIN
    void realCapture() {
        QList<DisplayCapture> got;
        Capture::allDisplays([&](const QList<DisplayCapture> &c, const QString &) { got = c; });
        QCOMPARE(got.size(), QGuiApplication::screens().size());
        for (const auto &c : got) QCOMPARE(c.image.size(), (QSizeF(c.screen->size()) * c.screen->devicePixelRatio()).toSize());
    }

    void realHotKey() {
        HotKey key;
        QSignalSpy pressed(&key, &HotKey::activated), failed(&key, &HotKey::failed);
        key.registerCapture();
        QCOMPARE(failed.count(), 0);
        INPUT in[6] = {};
        const WORD keys[] = {VK_CONTROL, VK_SHIFT, '2', '2', VK_SHIFT, VK_CONTROL};
        for (int i = 0; i < 6; ++i) {
            in[i].type = INPUT_KEYBOARD;
            in[i].ki.wVk = keys[i];
            in[i].ki.dwFlags = i < 3 ? 0 : KEYEVENTF_KEYUP;
        }
        QCOMPARE(SendInput(6, in, sizeof(INPUT)), 6u);
        QTRY_COMPARE(pressed.count(), 1);
    }
#endif
};

int main(int argc, char **argv) {
    QApplication app(argc, argv);
    app.setQuitOnLastWindowClosed(false);
    Tests tests;
    return QTest::qExec(&tests, argc, argv);
}
#include "tests.moc"
