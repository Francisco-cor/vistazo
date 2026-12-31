import AppKit
import Combine
import CryptoKit
import LocalAuthentication

/// Private conversations, encrypted. Anybody can put one in, because that only needs the public key; reading
/// them needs the private key, which never leaves the Secure Enclave and asks for Touch ID or the password.
@MainActor
final class Vault: ObservableObject {
    /// Everything of a conversation in one file, so that not even its pictures are in sight.
    struct Bundle: Codable {
        var conversation: Conversation
        var capture: Data?
        var images: [String: Data]
    }
    enum Failure: LocalizedError {
        case unavailable, damaged
        var errorDescription: String? {
            switch self {
            case .unavailable: String(localized: "This Mac cannot lock private conversations. It needs a Secure Enclave and a login password.")
            case .damaged: String(localized: "This private conversation cannot be opened on this Mac.")
            }
        }
    }
    typealias Agreement = @Sendable (P256.KeyAgreement.PublicKey) throws -> SharedSecret
    /// Who has the private key. The tests bring another.
    struct Locksmith: Sendable {
        var isAvailable: @Sendable () -> Bool
        /// Makes the key the first time. Never asks anything.
        var publicKey: @Sendable (_ file: URL) throws -> P256.KeyAgreement.PublicKey
        /// Asks who is there. The second one ends what the first allows.
        var open: @Sendable (_ file: URL) async throws -> (Agreement, @Sendable () -> Void)
    }

    let folder: URL
    /// Empty while it is locked.
    @Published private(set) var conversations: [Conversation] = []
    @Published private(set) var isOpen = false
    @Published private(set) var count = 0
    /// Files that this Mac could not read. They stay where they are.
    @Published private(set) var unreadable = 0
    /// Also when it was not open: there can be private conversations that were just written.
    let didLock = PassthroughSubject<Void, Never>()
    private let locksmith: Locksmith
    private var agreement: Agreement?
    private var end: (@Sendable () -> Void)?
    private var isOpening = false
    private var closing: Task<Void, Never>?
    private var watchers: [(NotificationCenter, NSObjectProtocol)] = []
    /// How long it stays open.
    var patience = Duration.seconds(300)

    init(folder: URL, locksmith: Locksmith = .enclave) {
        self.folder = folder
        self.locksmith = locksmith
        count = files.count
        let lock: @Sendable (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.lock() } }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            watchers.append((workspace, workspace.addObserver(forName: name, object: nil, queue: .main, using: lock)))
        }
        let system = DistributedNotificationCenter.default()
        watchers.append((system, system.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main, using: lock)))
    }
    deinit { watchers.forEach { $0.0.removeObserver($0.1) } }

    var isAvailable: Bool { locksmith.isAvailable() }

    // MARK: Files

    private var keyFile: URL { folder.appending(path: "key") }
    private func file(_ id: UUID) -> URL { folder.appending(path: id.uuidString + ".vault") }
    private var files: [(id: UUID, url: URL)] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []).compactMap { url in
            guard url.pathExtension == "vault", let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { return nil }
            return (id, url)
        }
    }
    func contains(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: file(id).path) }

    /// Works while it is locked.
    func save(_ bundle: Bundle) throws {
        guard isAvailable else { throw Failure.unavailable }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let id = bundle.conversation.id
        let sealed = try Self.seal(encoder.encode(bundle), for: locksmith.publicKey(keyFile), name: id.uuidString)
        try sealed.write(to: file(id), options: .atomic)
        count = files.count
        guard isOpen else { return }
        conversations.removeAll { $0.id == id }
        conversations.insert(bundle.conversation, at: 0)
    }

    func delete(_ ids: Set<UUID>) {
        for id in ids { try? FileManager.default.removeItem(at: file(id)) }
        conversations.removeAll { ids.contains($0.id) && !contains($0.id) }
        count = files.count
    }

    /// The key stays: it says nothing without the conversations.
    func deleteAll() throws {
        var failure: Error?
        for (_, url) in files { do { try FileManager.default.removeItem(at: url) } catch { failure = error } }
        conversations.removeAll { !contains($0.id) }
        count = files.count
        if let failure { throw failure }
    }

    /// The date of the file is enough, so it does not have to be open.
    func prune(before limit: Date, keeping open: Set<UUID>) {
        delete(Set(files.filter { file in
            guard !open.contains(file.id), let date = try? file.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return false }
            return date < limit
        }.map(\.id)))
    }

    // MARK: Opening

    func unlock() async throws {
        guard !isOpen, !isOpening else { return }
        isOpening = true
        defer { isOpening = false }
        let (agreement, end) = try await locksmith.open(keyFile)
        let files = files
        let found = await Task.detached(priority: .userInitiated) {
            files.map { id, url in try? Self.read(url, id, agreement).conversation }
        }.value
        self.agreement = agreement
        self.end = end
        conversations = found.compactMap { $0 }.sorted { $0.updated > $1.updated }
        unreadable = found.count - conversations.count
        isOpen = true
        closing = Task { [weak self, patience] in
            try? await Task.sleep(for: patience)
            if !Task.isCancelled { self?.lock() }
        }
    }

    func lock() {
        closing?.cancel()
        closing = nil
        end?()
        end = nil
        agreement = nil
        if isOpen { isOpen = false }
        if !conversations.isEmpty { conversations = [] }
        // The answers that were drawn stay here after their window is gone.
        MarkdownView.forget()
        didLock.send()
    }

    /// With its pictures. Only while it is open.
    func open(_ id: UUID) -> Bundle? {
        guard let agreement else { return nil }
        return try? Self.read(file(id), id, agreement)
    }

    // MARK: Encryption

    private nonisolated static func read(_ url: URL, _ id: UUID, _ agreement: Agreement) throws -> Bundle {
        let bundle = try PropertyListDecoder().decode(Bundle.self, from: unseal(Data(contentsOf: url), name: id.uuidString, agreement))
        guard bundle.conversation.id == id else { throw Failure.damaged }
        return bundle
    }

    private nonisolated static let mark = Data("VISTAZO1".utf8)

    /// A new key for each time, agreed with the public one: P-256, HKDF and AES-256-GCM. The name of the file is
    /// authenticated too, so one conversation cannot take the place of another.
    nonisolated static func seal(_ data: Data, for key: P256.KeyAgreement.PublicKey, name: String) throws -> Data {
        let once = P256.KeyAgreement.PrivateKey(), head = mark + once.publicKey.x963Representation
        let secret = try once.sharedSecretFromKeyAgreement(with: key)
        return try head + AES.GCM.seal(data, using: symmetric(secret, head), authenticating: head + Data(name.utf8)).combined!
    }

    nonisolated static func unseal(_ data: Data, name: String, _ agreement: Agreement) throws -> Data {
        let data = Data(data), size = mark.count + 65
        guard data.count > size, data.prefix(mark.count) == mark else { throw Failure.damaged }
        let head = Data(data.prefix(size))
        let secret = try agreement(P256.KeyAgreement.PublicKey(x963Representation: head.dropFirst(mark.count)))
        return try AES.GCM.open(.init(combined: data.dropFirst(size)), using: symmetric(secret, head), authenticating: head + Data(name.utf8))
    }

    private nonisolated static func symmetric(_ secret: SharedSecret, _ head: Data) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: head, outputByteCount: 32)
    }
}

extension Vault.Locksmith {
    private static var access: SecAccessControl? {
        SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], nil)
    }

    /// The file has the key wrapped by the Secure Enclave of this Mac, and is of no use anywhere else.
    static let enclave = Vault.Locksmith(
        isAvailable: { SecureEnclave.isAvailable && LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) },
        publicKey: { file in
            // One that cannot be read is an error. Another in its place would lose what is already locked.
            if FileManager.default.fileExists(atPath: file.path) {
                return try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: Data(contentsOf: file)).publicKey
            }
            guard let access else { throw Vault.Failure.unavailable }
            let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
            // Complete or not at all, and moving fails if there is one already.
            let new = file.appendingPathExtension("new")
            try key.dataRepresentation.write(to: new, options: .atomic)
            try FileManager.default.moveItem(at: new, to: file)
            return key.publicKey
        },
        open: { file in
            guard let access else { throw Vault.Failure.unavailable }
            let data = try Data(contentsOf: file), context = LAContext()
            _ = try await context.evaluateAccessControl(access, operation: .useKeyKeyExchange, localizedReason: String(localized: "show your private conversations"))
            let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: data, authenticationContext: context)
            return ({ try key.sharedSecretFromKeyAgreement(with: $0) }, { context.invalidate() })
        })
}
