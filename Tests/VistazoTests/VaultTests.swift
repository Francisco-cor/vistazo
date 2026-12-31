import AppKit
import CryptoKit
import Foundation
import Testing
@testable import Vistazo

/// A key in memory, and somebody who may not be who they should.
private final class Door: @unchecked Sendable {
    let key = P256.KeyAgreement.PrivateKey()
    var isOwner = true, asked = 0, ended = 0
    struct Stranger: Error {}
    var locksmith: Vault.Locksmith {
        .init(isAvailable: { true }, publicKey: { [key] _ in key.publicKey }, open: { [self] _ in
            asked += 1
            guard isOwner else { throw Stranger() }
            return ({ [key] in try key.sharedSecretFromKeyAgreement(with: $0) }, { [self] in ended += 1 })
        })
    }
}

@MainActor @Suite struct VaultTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "VistazoTests-\(UUID().uuidString)")
    private let door = Door()
    private let settings = AppSettings(defaults: UserDefaults(suiteName: "VistazoTests-\(UUID().uuidString)")!)
    private let history: HistoryStore
    private var vault: Vault { history.vault }

    init() { history = HistoryStore(folder: folder, locksmith: door.locksmith) }

    private func session(_ c: Conversation = Conversation(withoutCapture: true), capture: Data? = nil, isSaved: Bool = false) -> ChatSession {
        ChatSession(conversation: c, captureData: capture, isSaved: isSaved, settings: settings, history: history, key: { _ in throw AIError.missingKey(.anthropic) })
    }
    private func send(_ text: String, _ s: ChatSession) async throws {
        s.send(text)
        for _ in 0..<200 where s.isAnswering { try await Task.sleep(for: .milliseconds(10)) }
    }
    private var everything: Data {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        return files.reduce(into: Data()) { $0 += Data($1.lastPathComponent.utf8) + ((try? Data(contentsOf: $1)) ?? Data()) }
    }

    @Test func aPrivateConversationIsOnlyKeptLocked() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        settings[.anthropic].hasKey = true
        settings.privateChats = .locked
        let png = try #require(ImageFile.png(CanvasTests.note("secret")))
        let s = session(Conversation(), capture: png)
        s.setPrivate(true)
        try await send("My password is swordfish", s)
        #expect(door.asked == 0 && vault.count == 1 && vault.conversations.isEmpty && history.conversations.isEmpty)
        let disk = everything
        #expect(disk.range(of: Data("swordfish".utf8)) == nil && disk.range(of: png.prefix(60)) == nil && !disk.isEmpty)
        #expect(HistoryStore(folder: folder, locksmith: door.locksmith).conversations.isEmpty)

        door.isOwner = false
        await #expect(throws: Door.Stranger.self) { try await vault.unlock() }
        #expect(!vault.isOpen && vault.conversations.isEmpty && vault.open(s.conversation.id) == nil)

        door.isOwner = true
        try await vault.unlock()
        #expect(vault.conversations.map(\.title) == ["My password is swordfish"] && vault.open(s.conversation.id)?.capture == png)

        // Going on with it from the history keeps it locked.
        let pool = SessionPool(settings: settings, history: history)
        let again = try #require(pool.locked(s.conversation.id))
        #expect(again.isPrivate && again.captureData == png)
        vault.lock()
        #expect(door.ended == 1 && vault.conversations.isEmpty && pool.locked(UUID()) == nil)
        try await send("And my user is captain", again)
        #expect(vault.count == 1 && history.conversations.isEmpty && everything.range(of: Data("captain".utf8)) == nil)
        try await vault.unlock()
        #expect(vault.conversations.first?.messages.last?.text == "And my user is captain")

        // Deleted while a window still has it: it does not come back.
        vault.delete([s.conversation.id])
        try await send("Hello?", again)
        #expect(vault.count == 0 && history.conversations.isEmpty)
    }

    /// Closing the history locks it, and then nothing of what was open there stays in memory.
    @Test(.enabled(if: NSScreen.main != nil)) func lockingForgetsWhatWasOnTheScreen() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        settings[.anthropic].hasKey = true
        settings.privateChats = .locked
        let answer = "The **secret** is $x^2$ \(UUID())", pool = SessionPool(settings: settings, history: history), pick = HistoryPick()
        let c = Conversation(messages: [ChatMessage(role: .user, text: "Which one?"), ChatMessage(role: .assistant, text: answer)], withoutCapture: true)
        try vault.save(.init(conversation: c, images: [:]))
        try await vault.unlock()
        _ = mathFonts
        var window: NSWindow? = HistoryView(history: history, settings: settings, pool: pool, openSettings: {}, pick: pick).showingPrivate().window
        window?.isReleasedWhenClosed = false
        window?.orderFrontRegardless()
        pick.selection = [c.id]
        try await Task.sleep(for: .milliseconds(500))
        // Another test may have locked in the meantime.
        _ = MarkdownView(text: answer).body
        _ = FormulaImage.make("x^2", size: 16, isDisplay: true)
        weak var session = pool.locked(c.id)
        #expect(session != nil && MarkdownView.remembers(answer) && !FormulaImage.isEmpty)
        window?.close()
        vault.lock()
        #expect(!MarkdownView.remembers(answer) && FormulaImage.isEmpty && pick.selection.isEmpty)
        // As the app does: a closed window does not draw again, and would keep what it had.
        window?.contentViewController = nil
        window = nil
        for _ in 0..<100 where session != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(session == nil)
    }

    /// The history opens again without asking who is there, so a private one written in it cannot be waiting.
    @Test func lockingAlsoTakesTheNewOneOfTheHistory() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        settings[.anthropic].hasKey = true
        settings.privateChats = .locked
        let pool = SessionPool(settings: settings, history: history), pick = HistoryPick()
        pick.start(pool)
        let fresh = try #require(pick.fresh)
        fresh.setPrivate(true)
        fresh.draft = "Not sent yet"
        pick.lock(keeping: [])
        #expect(pick.isNew && pick.fresh === fresh)
        // Without a real key it fails, but the question is already in the vault.
        fresh.send("My password is swordfish")
        fresh.stop()
        #expect(vault.count == 1)
        pick.lock(keeping: [])
        #expect(!pick.isNew && pick.fresh == nil)
    }

    @Test func neverSavedStaysTheDefaultAndIsNotUndone() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        settings[.anthropic].hasKey = true
        let s = session()
        s.setPrivate(true)
        try await send("Do not keep this", s)
        // Changing the setting later does not keep what was promised not to be.
        settings.privateChats = .locked
        try await send("Nor this", s)
        #expect(vault.count == 0 && history.conversations.isEmpty && !s.isKept)
        // With the history off nothing is kept, locked or not.
        settings.keepHistory = false
        let other = session()
        other.setPrivate(true)
        try await send("Nor this one", other)
        #expect(vault.count == 0 && history.conversations.isEmpty)
    }

    /// The part that was already in the history stays there, and the rest goes to the vault.
    @Test func aSavedConversationThatBecomesPrivate() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        settings[.anthropic].hasKey = true
        settings.privateChats = .locked
        let s = session()
        try await send("Open question", s)
        s.setPrivate(true)
        try await send("Secret question", s)
        #expect(history.conversations.map(\.title) == ["Open question"] && vault.count == 1)
        #expect(everything.range(of: Data("Secret question".utf8)) == nil)
        try await vault.unlock()
        #expect(vault.conversations.first?.id != s.conversation.id)
        try history.deleteAll()
        #expect(vault.count == 0 && vault.conversations.isEmpty && history.conversations.isEmpty)
    }

    @Test func changedOrSwappedFilesAreRejected() async throws {
        let data = Data("hello".utf8), sealed = try Vault.seal(data, for: door.key.publicKey, name: "a")
        let mine: Vault.Agreement = { [door] in try door.key.sharedSecretFromKeyAgreement(with: $0) }
        #expect(try Vault.unseal(sealed, name: "a", mine) == data)
        #expect(try Vault.seal(data, for: door.key.publicKey, name: "a") != sealed)
        #expect(throws: (any Error).self) { try Vault.unseal(sealed, name: "b", mine) }
        #expect(throws: (any Error).self) { try Vault.unseal(sealed, name: "a") { try P256.KeyAgreement.PrivateKey().sharedSecretFromKeyAgreement(with: $0) } }
        for i in sealed.indices {
            var other = sealed
            other[i] ^= 1
            #expect(throws: (any Error).self) { try Vault.unseal(other, name: "a", mine) }
        }
        #expect(throws: (any Error).self) { try Vault.unseal(sealed.prefix(40), name: "a", mine) }
    }

    @Test func oldOnesAreDeletedWithoutOpeningAndItLocksAlone() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = Conversation(messages: [ChatMessage(role: .user, text: "old")]), new = Conversation(messages: [ChatMessage(role: .user, text: "new")])
        for c in [old, new] { try vault.save(.init(conversation: c, images: [:])) }
        let url = vault.folder.appending(path: old.id.uuidString + ".vault")
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-40 * 86400)], ofItemAtPath: url.path)
        history.prune(days: 30, keeping: [old.id])
        #expect(vault.count == 2)
        history.prune(days: 30)
        #expect(vault.count == 1 && door.asked == 0)
        // A damaged one is counted, not deleted.
        try Data("rubbish".utf8).write(to: vault.folder.appending(path: UUID().uuidString + ".vault"))
        vault.patience = .milliseconds(100)
        try await vault.unlock()
        #expect(vault.conversations.map(\.title) == ["new"] && vault.unreadable == 1)
        for _ in 0..<100 where vault.isOpen { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!vault.isOpen && vault.conversations.isEmpty)
    }

    /// The real key: it locks without asking, and is not made again.
    @Test(.enabled(if: Vault.Locksmith.enclave.isAvailable())) func theSecureEnclaveLocksWithoutAsking() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "key"), first = try Vault.Locksmith.enclave.publicKey(file)
        #expect(try Vault.Locksmith.enclave.publicKey(file).rawRepresentation == first.rawRepresentation)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["key"])
        try Data("broken".utf8).write(to: file)
        #expect(throws: (any Error).self) { try Vault.Locksmith.enclave.publicKey(file) }
        #expect(try Data(contentsOf: file) == Data("broken".utf8))
    }
}
