import AppKit
import Testing
@testable import Vistazo

@MainActor @Suite(.serialized) struct PerformanceTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VISTAZO_BENCHMARK"] != nil))
    func repeatedOperations() async throws {
        let settings = CanvasTests.settings()
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HistoryStore(folder: folder)
        let clock = ContinuousClock()
        for i in 0..<500 {
            try store.save(Conversation(messages: [ChatMessage(role: .user, text: "Question \(i)"),
                ChatMessage(role: .assistant, text: String(repeating: "Answer ", count: 512))], withoutCapture: true))
        }
        for _ in 0..<3 {
            let start = clock.now
            let loaded = HistoryStore(folder: folder, loadImmediately: false)
            print("BENCH history init", start.duration(to: clock.now))
            await loaded.load()
            print("BENCH history ready", start.duration(to: clock.now))
            #expect(loaded.conversations.count == 500)
        }
        let png = try #require(ImageFile.png(CanvasTests.wallpaper(2560, 1440)))
        let pool = SessionPool(settings: settings, history: store)
        let session = pool.new(capture: png)
        _ = try await session.attachments([])
        for _ in 0..<3 {
            print("BENCH attachment", try await clock.measure { _ = try await session.attachments([]) })
        }
        let chats = ChatWindows(settings: settings, pool: pool)
        defer { chats.windows.forEach { $0.close() } }
        for item in store.conversations.prefix(5) { chats.resume(item) }
        let menu = StatusMenu(history: store, settings: settings, chats: chats) { _ in }
        try await Task.sleep(for: .milliseconds(500))
        for _ in 0..<3 {
            print("BENCH menu", clock.measure { menu.menuNeedsUpdate(menu.menu) })
            let bytes = menu.open.cards.compactMap { $0.picture?.representations.first as? NSBitmapImageRep }
                .reduce(0) { $0 + $1.bytesPerRow * $1.pixelsHigh }
            print("BENCH bytes", bytes)
        }
    }
}
