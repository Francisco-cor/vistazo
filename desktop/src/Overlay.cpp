#include "Overlay.h"
#include <QButtonGroup>
#include <QHBoxLayout>
#include <QKeyEvent>
#include <QMouseEvent>
#include <QPainter>
#include <QPainterPath>
#include <QToolButton>

Overlay::Overlay(DisplayCapture c)
    : QWidget(nullptr, Qt::FramelessWindowHint | Qt::WindowStaysOnTopHint | Qt::Window), capture(std::move(c)) {
    setScreen(capture.screen);
    setAttribute(Qt::WA_OpaquePaintEvent);
    setFocusPolicy(Qt::StrongFocus);
    setCursor(Qt::CrossCursor);
    setWindowTitle("Vistazo");

    bar = new QWidget(this);
    bar->setObjectName("bar");
    bar->setAttribute(Qt::WA_StyledBackground);
    bar->setCursor(Qt::ArrowCursor);
    bar->setStyleSheet("#bar{background:#262629;border-radius:9px} QToolButton{color:white;border:0;border-radius:6px;padding:6px 10px}"
                       "QToolButton:hover{background:#45454a} QToolButton:checked{background:#1f8fff}");
    auto *row = new QHBoxLayout(bar);
    row->setContentsMargins(6, 6, 6, 6);
    row->setSpacing(2);
    const auto button = [&](const QString &text, const QString &tip) {
        auto *b = new QToolButton(bar);
        b->setText(text);
        b->setToolTip(tip);
        b->setFocusPolicy(Qt::NoFocus);
        row->addWidget(b);
        return b;
    };
    tools = new QButtonGroup(this);
    for (const auto &[t, name] : {std::pair{Tool::Region, tr("Area")}, {Tool::Pen, tr("Pen")}, {Tool::Arrow, tr("Arrow")}, {Tool::Rectangle, tr("Rectangle")}}) {
        auto *b = button(name, name);
        b->setCheckable(true);
        tools->addButton(b, int(t));
    }
    tools->button(int(tool))->setChecked(true);
    connect(tools, &QButtonGroup::idClicked, this, [this](int id) { setTool(Tool(id)); });
    connect(button(tr("Copy"), tr("Copy (Return)")), &QToolButton::clicked, this, &Overlay::copyRequested);
    connect(button(tr("Pin"), tr("Pin (Ctrl+P)")), &QToolButton::clicked, this, &Overlay::pinRequested);
    bar->hide();
}

void Overlay::setTool(Tool t) {
    tool = t;
    tools->button(int(t))->setChecked(true);
}

void Overlay::clearSelection() {
    region = {};
    draft.reset();
    anchor.reset();
    bar->hide();
    update();
}

QImage Overlay::result() const { return Renderer::exportImage(capture.image, capture.scale(), region, drawings.annotations()); }

void Overlay::paintEvent(QPaintEvent *) {
    QPainter p(this);
    p.drawImage(QRectF(rect()), capture.image);
    QPainterPath shade;
    shade.addRect(rect());
    if (!region.isEmpty()) {
        QPainterPath hole;
        hole.addRect(region);
        shade -= hole;
        p.save();
        p.setClipRect(region);
        for (const Annotation &a : drawings.annotations()) a.draw(p);
        if (draft) draft->draw(p);
        p.restore();
    }
    p.fillPath(shade, QColor(0, 0, 0, 110));
    if (!region.isEmpty()) {
        p.setPen(QPen(QColor("#1f8fff"), 1));
        p.drawRect(region);
    }
}

void Overlay::mousePressEvent(QMouseEvent *e) {
    if (e->button() != Qt::LeftButton) return;
    anchor = e->position();
    // A click inside keeps the area, or a double click would find nothing to copy.
    keepsArea = tool == Tool::Region && region.contains(*anchor);
    if (keepsArea) return;
    if (tool == Tool::Region || region.isEmpty()) {
        emit selectionStarted();
        region = {};
        bar->hide();
    } else {
        draft = Annotation{tool, {*anchor, *anchor}};
    }
    update();
}

void Overlay::mouseMoveEvent(QMouseEvent *e) {
    if (!anchor) return;
    if (keepsArea) {
        if ((e->position() - *anchor).manhattanLength() < 5) return;
        keepsArea = false;
        emit selectionStarted();
        bar->hide();
    }
    if (!draft) region = QRectF(*anchor, e->position()).normalized().intersected(QRectF(rect()));
    else if (draft->tool == Tool::Pen) draft->points.append(e->position());
    else draft->points.last() = e->position();
    update();
}

void Overlay::mouseReleaseEvent(QMouseEvent *e) {
    if (e->button() != Qt::LeftButton || !anchor) return;
    if (draft && !draft->isNegligible()) drawings.add(*draft);
    draft.reset();
    anchor.reset();
    if (region.width() < 3 || region.height() < 3) region = {};
    placeBar();
    update();
}

void Overlay::mouseDoubleClickEvent(QMouseEvent *e) {
    if (region.contains(e->position())) emit copyRequested();
}

void Overlay::keyPressEvent(QKeyEvent *e) {
    if (e->key() == Qt::Key_Escape) emit cancelled();
    else if (e->matches(QKeySequence::SelectAll)) {
        emit selectionStarted();
        region = rect();
        placeBar();
    } else if (e->matches(QKeySequence::Undo)) drawings.undo();
    else if (e->matches(QKeySequence::Redo)) drawings.redo();
    else if (region.isEmpty()) return QWidget::keyPressEvent(e);
    else if (e->key() == Qt::Key_Return || e->key() == Qt::Key_Enter || e->matches(QKeySequence::Copy)) emit copyRequested();
    else if (e->key() == Qt::Key_P && e->modifiers() == Qt::ControlModifier) emit pinRequested();
    else return QWidget::keyPressEvent(e);
    update();
}

void Overlay::placeBar() {
    if (region.isEmpty()) return bar->hide();
    bar->adjustSize();
    const int x = std::clamp(int(region.center().x()) - bar->width() / 2, 8, std::max(8, width() - bar->width() - 8));
    int y = int(region.bottom()) + 10;
    if (y + bar->height() > height() - 8) y = int(region.top()) - bar->height() - 10;
    if (y < 8) y = int(region.bottom()) - bar->height() - 10;
    bar->move(x, y);
    bar->show();
    bar->raise();
}
