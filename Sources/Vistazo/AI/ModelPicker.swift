import AppKit
import SwiftUI

/// Menu with the models that are switched on, grouped by provider.
struct ModelPicker: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var local: LocalModels
    var compact = false
    @State private var hovering = false
    var openSettings: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            let name = settings.currentModel?.name ?? String(localized: "No model")
            let picker = ModelButton(title: name, compact: compact) {
                ModelMenu(settings: settings, local: local, openSettings: openSettings)
            }
            if compact {
                HStack(spacing: 5) {
                    Text(verbatim: name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                }
                .accessibilityHidden(true)
                .padding(.horizontal, 7).frame(height: 28)
                .background(Color.primary.opacity(hovering ? 0.09 : 0), in: Capsule())
                .overlay(picker)
                .help(Text(verbatim: name))
                .onHover { hovering = $0 }
            } else {
                picker
            }
            if let done = local.overallProgress {
                ProgressView(value: done).progressViewStyle(.circular).controlSize(.small).help("Downloading a model")
            }
        }
    }
}

/// SwiftUI's menus cannot hold rows like `ModelRow`.
private struct ModelButton: NSViewRepresentable {
    var title: String
    var compact: Bool
    var content: () -> ModelMenu

    final class Button: NSPopUpButton {
        /// As wide as its title. By itself it would be as wide as the widest model.
        override var intrinsicContentSize: NSSize {
            let short = NSMenu()
            short.addItem(withTitle: title, action: nil, keyEquivalent: "")
            let copy = NSPopUpButton(frame: .zero, pullsDown: true)
            copy.controlSize = controlSize
            copy.font = font
            copy.menu = short
            return copy.intrinsicContentSize
        }
    }
    final class Coordinator: NSObject, NSMenuDelegate {
        var content: () -> ModelMenu
        /// Keeps the targets of the items alive.
        private var shown: ModelMenu?
        init(_ content: @escaping () -> ModelMenu) { self.content = content }

        func menuNeedsUpdate(_ menu: NSMenu) {
            // The first one is the title of the button.
            while menu.numberOfItems > 1 { menu.removeItem(at: 1) }
            let content = content()
            content.fill(menu)
            shown = content
        }
        func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) { ModelRow.refresh(menu, highlighted: item) }
    }
    func makeCoordinator() -> Coordinator { Coordinator(content) }

    func makeNSView(context: Context) -> Button {
        let button = Button(frame: .zero, pullsDown: true)
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = context.coordinator
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        button.menu = menu
        button.isTransparent = compact
        button.setAccessibilityLabel(String(localized: "Model"))
        return button
    }
    func updateNSView(_ button: Button, context: Context) {
        context.coordinator.content = content
        let size: NSControl.ControlSize = context.environment.controlSize == .small ? .small : .regular
        if button.controlSize != size {
            button.controlSize = size
            button.font = .systemFont(ofSize: NSFont.systemFontSize(for: size))
        }
        if button.item(at: 0)?.title != title {
            button.item(at: 0)?.title = title
            button.synchronizeTitleAndSelectedItem()
        }
        button.setAccessibilityValue(title)
        button.invalidateIntrinsicContentSize()
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Button, context: Context) -> CGSize? {
        compact ? proposal.replacingUnspecifiedDimensions() : nsView.intrinsicContentSize
    }
}

/// What the menu holds, and what its items do.
@MainActor
final class ModelMenu: NSObject {
    private let settings: AppSettings
    private let local: LocalModels
    private let openSettings: () -> Void

    init(settings: AppSettings, local: LocalModels, openSettings: @escaping () -> Void) {
        self.settings = settings
        self.local = local
        self.openSettings = openSettings
    }

    private final class Action: NSObject {
        let run: @MainActor () -> Void
        init(_ run: @escaping @MainActor () -> Void) { self.run = run }
    }
    private func item(_ title: String, _ run: @escaping @MainActor () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(perform(item:)), keyEquivalent: "")
        item.target = self
        item.representedObject = Action(run)
        return item
    }
    @objc private func perform(item: NSMenuItem) { (item.representedObject as? Action)?.run() }

    func fill(_ menu: NSMenu) {
        for provider in Provider.allCases {
            let models = settings.models(provider)
            guard !models.isEmpty else { continue }
            // A long list goes in a submenu, to leave the others at hand.
            if models.count > 8 {
                let parent = NSMenuItem(title: provider.name, action: nil, keyEquivalent: "")
                let list = NSMenu()
                list.autoenablesItems = false
                list.delegate = highlighter
                models.forEach { list.addItem(row($0)) }
                parent.submenu = list
                menu.addItem(parent)
            } else {
                menu.addItem(.sectionHeader(title: provider.name))
                models.forEach { menu.addItem(row($0)) }
            }
        }
        menu.addItem(.separator())
        let downloads = local.notInstalled.filter { !$0.isBig }
        if !downloads.isEmpty {
            let parent = NSMenuItem(title: String(localized: "Download a local model"), action: nil, keyEquivalent: "")
            let list = NSMenu()
            for m in downloads {
                if let done = local.progress[m.id] {
                    list.addItem(item(String(localized: "Cancel \(m.name) (\(LocalDownloads.percent(done)))")) { [local] in local.cancel(m) })
                } else {
                    list.addItem(item("\(m.name) · \(m.size)") { [local] in local.download(m) })
                }
            }
            parent.submenu = list
            menu.addItem(parent)
        }
        menu.addItem(item(String(localized: "Manage models…"), openSettings))
    }

    private let highlighter = Highlighter()
    private final class Highlighter: NSObject, NSMenuDelegate {
        func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) { ModelRow.refresh(menu, highlighted: item) }
    }

    /// A model, with how much it reasons in a submenu.
    private func row(_ model: AIModel) -> NSMenuItem {
        let isCurrent = settings.currentModel?.id == model.id, effort = settings.effort(of: model)
        let item = item(model.name) { [settings] in settings.choose(model) }
        item.state = isCurrent ? .on : .off
        if let effort {
            let levels = NSMenu()
            levels.addItem(.sectionHeader(title: String(localized: "Reasoning")))
            for level in model.levels {
                let choice = self.item(level.name) { [settings] in settings.choose(model, effort: level) }
                choice.state = level == effort ? .on : .off
                levels.addItem(choice)
            }
            item.submenu = levels
        }
        item.view = ModelRow(name: model.name, effort: effort?.name, isCurrent: isCurrent) { [settings] in settings.choose(model) }
        return item
    }
}

/// An item that can be chosen even though it has a submenu, and that shows its arrow only when it is
/// the current one or the pointer is over it. AppKit's own items do neither.
final class ModelRow: NSView {
    private let choose: () -> Void
    private let check = NSImageView(), name: NSTextField, effort: NSTextField, arrow = NSImageView()
    private let selection = NSVisualEffectView()
    private let isCurrent: Bool
    private(set) var isHighlighted = false { didSet { if isHighlighted != oldValue { update() } } }
    /// Whether the arrow is on show.
    var showsLevels: Bool { !arrow.isHidden }

    static let height: CGFloat = 24, textStart: CGFloat = 30

    init(name title: String, effort level: String?, isCurrent: Bool, choose: @escaping () -> Void) {
        self.choose = choose
        self.isCurrent = isCurrent
        name = NSTextField(labelWithString: title)
        effort = NSTextField(labelWithString: level ?? "")
        super.init(frame: .zero)
        let font = NSFont.menuFont(ofSize: 0)
        name.font = font
        effort.font = .menuFont(ofSize: font.pointSize - 2)
        check.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        arrow.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        selection.material = .selection
        selection.isEmphasized = true
        selection.state = .active
        selection.wantsLayer = true
        selection.layer?.cornerRadius = 8
        selection.layer?.cornerCurve = .continuous
        [selection, check, name, effort, arrow].forEach(addSubview)
        hasLevels = level != nil
        let width = Self.textStart + ceil(Self.size(name).width) + (hasLevels ? 24 + ceil(Self.size(effort).width) + 36 : 20)
        frame = CGRect(x: 0, y: 0, width: width, height: Self.height)
        autoresizingMask = .width
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(level.map { "\(title), \($0)" } ?? title)
        update()
    }
    required init?(coder: NSCoder) { fatalError() }
    private var hasLevels = false

    /// The intrinsic size of a label leaves out its margins, and then the last letter is cut.
    private static func size(_ v: NSView) -> NSSize { (v as? NSTextField)?.cell?.cellSize ?? v.intrinsicContentSize }

    override func layout() {
        super.layout()
        func place(_ v: NSView, x: CGFloat, width: CGFloat? = nil) {
            let size = Self.size(v)
            v.frame = CGRect(x: x, y: ((bounds.height - size.height) / 2).rounded(), width: width ?? ceil(size.width), height: size.height)
        }
        selection.frame = bounds.insetBy(dx: 5, dy: 0)
        place(check, x: 13)
        place(name, x: Self.textStart - 2)
        place(arrow, x: bounds.width - 19 - arrow.intrinsicContentSize.width)
        place(effort, x: arrow.frame.minX - 6 - ceil(Self.size(effort).width))
    }

    private func update() {
        let color: NSColor = isHighlighted ? .selectedMenuItemTextColor : .labelColor
        selection.isHidden = !isHighlighted
        check.isHidden = !isCurrent
        effort.isHidden = !hasLevels || !(isCurrent || isHighlighted)
        arrow.isHidden = effort.isHidden
        name.textColor = color
        check.contentTintColor = color
        arrow.contentTintColor = color
        effort.textColor = isHighlighted ? color.withAlphaComponent(0.8) : .secondaryLabelColor
    }

    /// `isHighlighted` of the items changes after the delegate hears about it.
    static func refresh(_ menu: NSMenu, highlighted: NSMenuItem?) {
        for item in menu.items { (item.view as? ModelRow)?.isHighlighted = item === highlighted }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseUp(with event: NSEvent) { pick() }

    func pick() {
        var menu = enclosingMenuItem?.menu
        while let parent = menu?.supermenu { menu = parent }
        menu?.cancelTracking()
        choose()
    }
}
