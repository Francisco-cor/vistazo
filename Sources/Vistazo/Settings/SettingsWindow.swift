import SwiftUI

@MainActor
enum SettingsWindow {
    static let size = NSSize(width: 580, height: 500)

    static func make(settings: AppSettings, history: HistoryStore, onRecording: @escaping (Bool) -> Void,
                     openHistory: @escaping () -> Void) -> NSWindow {
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        func add(_ title: String, _ symbol: String, _ view: some View) {
            let controller = NSHostingController(rootView: view.frame(width: size.width, height: size.height))
            controller.title = title
            // The tabs do not take their size from the pages: without this the window is 500 points
            // wide and cuts them.
            controller.preferredContentSize = size
            let item = NSTabViewItem(viewController: controller)
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            tabs.addTabViewItem(item)
        }
        add(String(localized: "General"), "gearshape", GeneralSettings(settings: settings, setRecording: onRecording))
        add(String(localized: "AI Providers"), "sparkles", ProvidersSettings(settings: settings))
        add(String(localized: "History"), "clock", HistorySettings(settings: settings, history: history, openHistory: openHistory))
        tabs.preferredContentSize = size
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.toolbarStyle = .preference
        window.setContentSize(size)
        window.center()
        return window
    }
}
