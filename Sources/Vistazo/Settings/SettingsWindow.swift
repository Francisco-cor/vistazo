import SwiftUI

/// The settings window. It takes the height of each page, as System Settings panels used to.
@MainActor
final class SettingsWindow: NSTabViewController {
    static let width: CGFloat = 580

    static func make(settings: AppSettings, history: HistoryStore, onRecording: @escaping (Bool) -> Void,
                     openHistory: @escaping () -> Void) -> NSWindow {
        let tabs = SettingsWindow()
        tabs.tabStyle = .toolbar
        func add(_ title: String, _ symbol: String, height: CGFloat, _ view: some View) {
            let size = NSSize(width: width, height: height)
            let controller = NSHostingController(rootView: view.frame(width: size.width, height: size.height))
            controller.title = title
            // The tabs do not take their size from the pages: without this the window is 500 points
            // wide and cuts them.
            controller.preferredContentSize = size
            let item = NSTabViewItem(viewController: controller)
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            tabs.addTabViewItem(item)
        }
        add(String(localized: "General"), "gearshape", height: 510, GeneralSettings(settings: settings, setRecording: onRecording))
        add(String(localized: "Models"), "cpu", height: 640, ModelsSettings(settings: settings))
        add(String(localized: "History"), "clock", height: 440, HistorySettings(settings: settings, history: history, openHistory: openHistory))
        add(String(localized: "Quick Questions"), "text.bubble", height: 510, QuickQuestionSettings(settings: settings))
        if CaptureTranslation.isAvailable {
            add(String(localized: "Translation"), "translate", height: 560, TranslationSettings(settings: settings))
        }
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.toolbarStyle = .preference
        tabs.fit(window, animate: false)
        window.center()
        return window
    }

    override func tabView(_ tabView: NSTabView, didSelect item: NSTabViewItem?) {
        super.tabView(tabView, didSelect: item)
        if let window = view.window { fit(window, animate: window.isVisible) }
    }

    /// Keeps the title bar where it is.
    private func fit(_ window: NSWindow, animate: Bool) {
        guard tabViewItems.indices.contains(selectedTabViewItemIndex),
              let size = tabViewItems[selectedTabViewItemIndex].viewController?.preferredContentSize else { return }
        preferredContentSize = size
        let bars = window.frame.height - window.contentLayoutRect.height
        var frame = window.frame
        frame.origin.y += frame.height - size.height - bars
        frame.size = NSSize(width: size.width, height: size.height + bars)
        window.setFrame(frame, display: true, animate: animate)
    }
}

/// The name of a setting with a small colored icon.
struct SettingLabel: View {
    let title: LocalizedStringKey
    let symbol: String
    let color: Color
    init(_ title: LocalizedStringKey, _ symbol: String, _ color: Color) { self.title = title; self.symbol = symbol; self.color = color }

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityHidden(true)
            Text(title)
        }
    }
}

/// Explains a group of settings, below it. Without the frame macOS aligns it to the right.
struct SettingFooter: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }
    var body: some View {
        Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
