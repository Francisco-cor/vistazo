import CoreGraphics
import Foundation

struct Conversation: Codable, Identifiable, Equatable {
    var id = UUID()
    var created = Date()
    var updated = Date()
    var messages: [ChatMessage] = []
    /// It was started by writing.
    var withoutCapture: Bool?

    var title: String { messages.first { $0.role == .user }?.text ?? "" }

    func matches(_ query: String) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace)
        return words.allSatisfy { word in
            messages.contains { $0.text.localizedStandardContains(word) || $0.model?.name.localizedStandardContains(word) == true }
        }
    }
}

/// One folder per conversation, with `conversation.json`, `capture.png` if there was one, and the pictures added later.
@MainActor
final class HistoryStore: ObservableObject {
    @Published private(set) var conversations: [Conversation] = []
    let folder: URL
    /// Inside, so its size counts and it goes wherever the history goes.
    let vault: Vault
    @Published private(set) var isLoading = false
    private var revision = 0

    init(folder: URL = URL.applicationSupportDirectory.appending(path: "Vistazo/History"), loadImmediately: Bool = true, locksmith: Vault.Locksmith = .enclave) {
        self.folder = folder
        vault = Vault(folder: folder.appending(path: "Vault"), locksmith: locksmith)
        isLoading = !loadImmediately
        if loadImmediately { conversations = Self.read(folder) }
    }

    /// Read off the main actor. A save or deletion during launch invalidates that snapshot.
    func load() async {
        while isLoading {
            let version = revision
            let result = await Task.detached(priority: .userInitiated) { [folder] in Self.read(folder) }.value
            guard version == revision else { continue }
            conversations = result
            isLoading = false
        }
    }

    nonisolated private static func read(_ folder: URL) -> [Conversation] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return items.compactMap { item in
            // An unreadable entry is skipped, never deleted.
            guard let data = try? Data(contentsOf: item.appending(path: "conversation.json")) else { return nil }
            return try? decoder.decode(Conversation.self, from: data)
        }.sorted { $0.updated > $1.updated }
    }

    func save(_ c: Conversation, capture: Data? = nil, images: [String: Data] = [:]) throws {
        let dir = directory(c.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        if let capture { try capture.write(to: dir.appending(path: "capture.png"), options: .atomic) }
        for (name, data) in images { try data.write(to: dir.appending(path: name), options: .atomic) }
        try Self.encoder.encode(c).write(to: dir.appending(path: "conversation.json"), options: .atomic)
        revision += 1
        conversations.removeAll { $0.id == c.id }
        conversations.insert(c, at: conversations.firstIndex { $0.updated <= c.updated } ?? conversations.endIndex)
    }

    func capture(_ id: UUID) -> Data? { try? Data(contentsOf: directory(id).appending(path: "capture.png")) }

    /// The picture that represents a conversation in a list.
    func cover(_ c: Conversation) -> Data? {
        capture(c.id) ?? c.messages.lazy.compactMap { $0.images?.first }.first.flatMap { image($0, of: c.id) }
    }

    func thumbnail(_ c: Conversation) async -> CGImage? {
        let dir = directory(c.id)
        let first = c.messages.lazy.compactMap { $0.images?.first }.first
        return await Task.detached(priority: .utility) {
            let url = dir.appending(path: "capture.png")
            let data = (try? Data(contentsOf: url)) ?? first.flatMap { try? Data(contentsOf: dir.appending(path: $0)) }
            return data.flatMap { ImageFile.open($0, maxSide: 160) }
        }.value
    }

    func image(_ name: String, of id: UUID) -> Data? { try? Data(contentsOf: directory(id).appending(path: name)) }

    /// What the whole history takes on disk.
    nonisolated func size() -> Int {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])?.allObjects as? [URL] ?? []
        return files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    func delete(_ ids: Set<UUID>) {
        revision += 1
        for id in ids {
            let dir = directory(id)
            do { try FileManager.default.removeItem(at: dir) } catch {
                // Keep showing what is still on disk.
                if FileManager.default.fileExists(atPath: dir.path) { continue }
            }
            conversations.removeAll { $0.id == id }
        }
    }

    // Include incomplete saves and unreadable transcripts, but leave unrelated files alone.
    func deleteAll() throws {
        revision += 1
        try vault.deleteAll()
        let manager = FileManager.default
        let items: [URL]
        do {
            items = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])
        } catch CocoaError.fileReadNoSuchFile {
            conversations = []
            return
        }
        var failure: Error?
        for item in items where UUID(uuidString: item.lastPathComponent) != nil {
            do {
                guard try item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { continue }
                try manager.removeItem(at: item)
            } catch { failure = error }
        }
        conversations.removeAll { !manager.fileExists(atPath: directory($0.id).path) }
        if let failure { throw failure }
    }

    /// Deletes conversations with no activity in the last `days` days, except the open ones: they could not be saved again.
    func prune(days: Int, keeping open: Set<UUID> = [], now: Date = .now) {
        guard days > 0, let limit = Calendar.current.date(byAdding: .day, value: -days, to: now) else { return }
        vault.prune(before: limit, keeping: open)
        delete(Set(conversations.filter { $0.updated < limit && !open.contains($0.id) }.map(\.id)))
    }

    private func directory(_ id: UUID) -> URL { folder.appending(path: id.uuidString) }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
}
