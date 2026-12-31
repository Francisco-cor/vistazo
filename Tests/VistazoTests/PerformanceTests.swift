import AppKit
import CryptoKit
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

    /// A large blur or pixelation that grows on a 5K capture. The marks of the export tell whether its pixels changed.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VISTAZO_BENCHMARK"] != nil))
    func draggingAnEffect() throws {
        let base = CanvasTests.wallpaper(5120, 2880)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let screen = try #require(CGContext(data: nil, width: 5120, height: 2880, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        screen.translateBy(x: 0, y: 2880)
        screen.scaleBy(x: 2, y: -2)
        for tool in [Tool.blur, .pixelate] {
            // Core Image takes a while to give back the memory of the previous one.
            Thread.sleep(forTimeInterval: 3)
            let renderer = Renderer(base: base, scale: 2), clock = ContinuousClock(), before = Self.memory()
            var a = Annotation(tool: tool, points: [CGPoint(x: 40, y: 40), .zero], style: InkStyle(width: 8))
            var times: [Duration] = [], peak = before
            for i in 0..<60 {
                a.points[1] = CGPoint(x: 1300 + CGFloat(i) * 20, y: 700 + CGFloat(i) * 11)
                // As the events of a mouse.
                usleep(16000)
                times.append(clock.measure { autoreleasepool { renderer.draw(a, in: screen) } })
                peak = max(peak, Self.memory())
            }
            times.sort()
            let area = CGRect(x: 0, y: 0, width: 2560, height: 1440)
            let out = try #require(renderer.export(area, annotations: [a])?.dataProvider?.data as Data?)
            let mark = SHA256.hash(data: out).prefix(6).map { String(format: "%02x", $0) }.joined()
            print("BENCH \(tool) median", times[30], "slowest", times[59], "memory +\((peak - before) >> 20) MB, at the end +\((Self.memory() - before) >> 20) MB, export", mark)
        }
    }

    /// What Activity Monitor calls the memory of the process.
    private static func memory() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return Int(info.phys_footprint)
    }
}
