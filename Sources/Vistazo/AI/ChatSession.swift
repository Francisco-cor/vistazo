import AppKit

/// A live conversation, usually about a capture. The chat panel and the history window share it.
@MainActor
final class ChatSession: ObservableObject {
    @Published private(set) var conversation: Conversation
    /// The answer being received, or nil.
    @Published private(set) var partial: String?
    @Published private(set) var error: String?
    /// The ChatGPT plan has no allowance left; the user can review it on OpenAI's page.
    @Published private(set) var reachedPlanLimit = false
    @Published var draft = ""
    /// It is looking on the web, maybe for these words.
    @Published private(set) var search: Search?
    /// What Google sent with its answers. Its terms do not let it be stored, so it lasts as long as the window.
    @Published private(set) var google: [UUID: GoogleResults] = [:]
    /// Pictures that will go with the next question.
    @Published private(set) var pending: [Picture] = []

    struct Search: Equatable { var query: String? }
    struct GoogleResults { var sources: [WebSource]; var suggestions: String? }
    struct Picture: Identifiable {
        /// Its file in the history.
        var id = UUID().uuidString + ".png"
        var png: Data
        var image: CGImage
    }
    /// Every question sends all of them again, and providers limit the size of a request.
    static let maxPictures = 10

    let captureData: Data?
    let image: CGImage?
    private let settings: AppSettings
    private let history: HistoryStore
    private let client: AIClient
    private let key: (Provider) async throws -> String
    private let searchKey: () throws -> String
    private var pictures: [String: Picture] = [:]
    private var task: Task<Void, Never>?
    private(set) var isSaved: Bool
    // Saves write the whole transcript. Once it includes a private turn, never persist it.
    @Published private(set) var hasPrivateTurns = false
    @Published private(set) var isPrivate = false
    var savesHistory: Bool { settings.keepHistory && !isPrivate }
    /// Its place in the vault. Decided with the first private turn: what was promised not to be saved never is.
    private var lockedID: UUID?
    private var wasLocked = false
    private var wantsLock: Bool { settings.keepHistory && settings.privateChats == .locked }
    /// It is private, and goes to the vault.
    var isLocked: Bool { isPrivate && wantsLock && (!hasPrivateTurns || lockedID != nil) }
    /// Something of it stays when its window closes.
    var isKept: Bool { savesHistory || isLocked }
    var vaultID: UUID? { lockedID }

    func setPrivate(_ value: Bool) {
        guard !hasPrivateTurns else { return }
        isPrivate = value
    }

    init(conversation: Conversation = Conversation(), captureData: Data?, isSaved: Bool = false, settings: AppSettings,
         history: HistoryStore, client: AIClient = AIClient(), key: @escaping (Provider) async throws -> String = Keychain.credential,
         searchKey: @escaping () throws -> String = Keychain.searchKey) {
        self.conversation = conversation
        self.captureData = captureData
        self.isSaved = isSaved
        image = captureData.flatMap(ImageFile.load)
        self.settings = settings
        self.history = history
        self.client = client
        self.key = key
        self.searchKey = searchKey
    }

    /// One from the vault, to go on with it. It goes back there.
    convenience init(locked: Vault.Bundle, settings: AppSettings, history: HistoryStore) {
        self.init(conversation: locked.conversation, captureData: locked.capture, settings: settings, history: history)
        for (name, png) in locked.images {
            if let image = ImageFile.load(png) { pictures[name] = Picture(id: name, png: png, image: image) }
        }
        isPrivate = true
        hasPrivateTurns = true
        lockedID = locked.conversation.id
        wasLocked = true
    }

    /// Nothing was asked, written or added yet.
    var isBlank: Bool { conversation.messages.isEmpty && image == nil && !hasUnsent }
    /// Something was written or added, but not sent.
    var hasUnsent: Bool { !draft.isEmpty || !pending.isEmpty }
    var isAnswering: Bool { partial != nil }
    var canRetry: Bool { !isAnswering && conversation.messages.last?.role == .user }

    func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isAnswering else { return }
        // A question that got no answer is replaced, because the roles have to alternate.
        // Its pictures stay.
        var images: [String] = []
        if let last = conversation.messages.last, last.role == .user {
            images = last.images ?? []
            conversation.messages.removeLast()
        }
        images += pending.map(\.id)
        pending.forEach { pictures[$0.id] = $0 }
        pending = []
        append(ChatMessage(role: .user, text: text, images: images.isEmpty ? nil : images))
        answer()
    }

    // MARK: Pictures

    /// The capture that started the conversation counts too.
    private var pictureCount: Int { (conversation.withoutCapture == true ? 0 : 1) + pending.count + conversation.messages.reduce(0) { $0 + ($1.images?.count ?? 0) } }
    var canAttach: Bool { pictureCount < Self.maxPictures }

    func attach(_ image: CGImage, scale: CGFloat = 1) {
        guard canAttach else { return error = String(localized: "A conversation can have up to \(Self.maxPictures) images.") }
        guard let png = ImageFile.png(image, scale: scale) else { return error = AIError.badImage.localizedDescription }
        pending.append(Picture(png: png, image: image))
    }

    func attach(files: [Data]) async {
        for data in files {
            guard let image = await Task.detached(operation: { ImageFile.open(data) }).value else {
                error = AIError.badImage.localizedDescription
                continue
            }
            attach(image)
        }
    }

    /// Changes a picture that was not sent yet for its edited version.
    func replace(_ id: String, with image: CGImage) {
        guard let i = pending.firstIndex(where: { $0.id == id }) else { return }
        guard let png = ImageFile.png(image) else { return error = AIError.badImage.localizedDescription }
        pending[i] = Picture(png: png, image: image)
    }

    func detach(_ id: String) { pending.removeAll { $0.id == id } }

    func picture(_ name: String) -> Picture? {
        if let p = pictures[name] { return p }
        guard let data = history.image(name, of: conversation.id), let image = ImageFile.load(data) else { return nil }
        let p = Picture(id: name, png: data, image: image)
        pictures[name] = p
        return p
    }

    // Image IDs are immutable, including after editing. NSCache can evict under pressure.
    private final class Prepared {
        let attachment: ImageAttachment
        init(_ attachment: ImageAttachment) { self.attachment = attachment }
    }
    private let prepared = NSCache<NSString, Prepared>()

    /// The capture and the added pictures, ready to send.
    func attachments(_ messages: [ChatMessage]) async throws -> (ImageAttachment?, AddedImages) {
        guard image != nil || conversation.withoutCapture == true else { throw AIError.badImage }
        let count = messages.reduce(image == nil ? 0 : 1) { $0 + ($1.images?.count ?? 0) }
        let maxBytes = count > 3 ? 1_300_000 : 3_500_000
        func prepare(_ name: String, _ image: CGImage) async throws -> ImageAttachment {
            let key = name as NSString
            if let cached = prepared.object(forKey: key), cached.attachment.data.count <= maxBytes {
                return cached.attachment
            }
            try Task.checkCancellation()
            let result = await Task.detached { ImageFile.attachment(image, maxBytes: maxBytes) }.value
            guard let result else { throw AIError.badImage }
            prepared.setObject(Prepared(result), forKey: key, cost: result.data.count)
            return result
        }

        var capture: ImageAttachment?
        if let image { capture = try await prepare("capture.png", image) }
        var added: AddedImages = [:]
        for message in messages {
            for name in message.images ?? [] {
                guard let p = picture(name) else { throw AIError.badImage }
                let attachment = try await prepare(name, p.image)
                added[message.id, default: []].append(attachment)
            }
        }
        return (capture, added)
    }

    // MARK: Answers

    func answer() {
        guard canRetry else { return }
        error = nil
        reachedPlanLimit = false
        guard let model = settings.currentModel else {
            error = String(localized: "Choose a model in Settings first.")
            return
        }
        partial = ""
        let messages = conversation.messages, effort = settings.effort(of: model)
        task = Task {
            var notice: ChatMessage.Notice?, stats: LocalStats?, sources: [WebSource] = [], suggestions: String?
            // Each change draws the whole answer again, and there can be a hundred a second.
            var waiting = "", shown = ContinuousClock.now - .seconds(1), later: Task<Void, Never>?
            @MainActor func show() {
                later?.cancel()
                later = nil
                guard !waiting.isEmpty else { return }
                partial? += waiting
                waiting = ""
                shown = .now
            }
            do {
                let (capture, added) = try await attachments(messages)
                let key = try await key(model.provider)
                let web: WebSearch? = if !settings.webSearch || !settings.canSearch { nil }
                    else if model.provider.searchesTheWeb { .builtIn } else { .brave(key: try searchKey()) }
                for try await event in client.stream(model, key: key, messages: messages, image: capture, added: added, effort: effort, conversation: conversation.id, search: web) {
                    switch event {
                    case .text(let t):
                        if search != nil { search = nil }
                        waiting += t
                        if shown.duration(to: .now) >= .milliseconds(80) { show() }
                        else if later == nil {
                            // The model may pause now, and this is not the end of what it said.
                            later = Task {
                                try? await Task.sleep(for: .milliseconds(80))
                                if !Task.isCancelled { show() }
                            }
                        }
                    case .searching(let query):
                        show()
                        search = Search(query: query ?? search?.query)
                        // What it said before searching is another paragraph.
                        if partial?.isEmpty == false, partial?.hasSuffix("\n") == false { partial? += "\n\n" }
                    case .source(let s): if !sources.contains(where: { $0.url == s.url }) { sources.append(s) }
                    case .suggestions(let html): suggestions = html
                    case .end(let n): notice = n
                    case .stats(let s): stats = s
                    }
                }
                if Task.isCancelled { notice = .stopped }
            } catch {
                if Task.isCancelled { notice = .stopped } else {
                    self.error = error.localizedDescription
                    reachedPlanLimit = error as? AIError == .planLimit
                    if error as? AIError == .signedOut { settings[.chatgpt].hasKey = false }
                    notice = .stopped
                }
            }
            show()
            finish(model, notice, stats, sources, suggestions)
        }
    }

    func stop() { task?.cancel() }

    private func finish(_ asked: AIModel, _ notice: ChatMessage.Notice?, _ stats: LocalStats?, _ sources: [WebSource], _ suggestions: String?) {
        let text = (partial ?? "").trimmingCharacters(in: .newlines)
        // The history needs to know who answered, not what else it could do.
        let model = AIModel(provider: asked.provider, model: asked.model, name: asked.name)
        // "Let me look for it" is not an answer.
        let onlySearched = search != nil
        partial = nil
        search = nil
        if text.isEmpty, notice == .truncated { error = String(localized: "The model used all its room to reason and did not get to answer. Try with less reasoning.") }
        if onlySearched, notice == nil { error = AIError.interrupted.localizedDescription }
        // Keep what arrived even if it was cut short.
        if !text.isEmpty && !onlySearched || notice == .refused {
            var message = ChatMessage(role: .assistant, text: text, model: model, notice: notice, stats: stats)
            if model.provider == .google {
                google[message.id] = GoogleResults(sources: sources, suggestions: suggestions)
            } else if !sources.isEmpty { message.sources = sources }
            append(message)
        }
    }

    private func append(_ message: ChatMessage) {
        if !savesHistory {
            // What was already in the history stays there, so this is another conversation.
            if !hasPrivateTurns, isPrivate, wantsLock { lockedID = isSaved ? UUID() : conversation.id }
            isPrivate = true
            hasPrivateTurns = true
        }
        conversation.messages.append(message)
        conversation.updated = .now
        if isLocked { return lockAway() }
        guard savesHistory else { return }
        // Deleted from the history while the answer was arriving: do not bring it back.
        if isSaved, !history.conversations.contains(where: { $0.id == conversation.id }) { return }
        do {
            // A previous write may have failed before saving its attachments.
            let names = isSaved ? message.images ?? [] : conversation.messages.flatMap { $0.images ?? [] }
            let images = Dictionary(names.compactMap { n in pictures[n].map { (n, $0.png) } }, uniquingKeysWith: { a, _ in a })
            try history.save(conversation, capture: isSaved ? nil : captureData, images: images)
            isSaved = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// If it fails it is only in this window; never in the open history.
    private func lockAway() {
        guard let lockedID else { return }
        // Deleted in the meantime.
        if wasLocked, !history.vault.contains(lockedID) { return }
        var copy = conversation
        copy.id = lockedID
        let names = copy.messages.flatMap { $0.images ?? [] }
        let images = Dictionary(names.compactMap { n in picture(n).map { (n, $0.png) } }, uniquingKeysWith: { a, _ in a })
        do {
            try history.vault.save(Vault.Bundle(conversation: copy, capture: captureData, images: images))
            wasLocked = true
        } catch { self.error = error.localizedDescription }
    }
}

/// Hands out one session per conversation, however many windows show it.
@MainActor
final class SessionPool {
    private let open = NSMapTable<NSUUID, ChatSession>.strongToWeakObjects()
    private let settings: AppSettings
    private let history: HistoryStore

    init(settings: AppSettings, history: HistoryStore) {
        self.settings = settings
        self.history = history
    }

    /// Without a capture, the conversation starts with only text.
    func new(capture: Data?) -> ChatSession {
        let s = ChatSession(conversation: Conversation(withoutCapture: capture == nil ? true : nil), captureData: capture, settings: settings, history: history)
        open.setObject(s, forKey: s.conversation.id as NSUUID)
        return s
    }

    /// Conversations that somebody has in a window.
    var openIDs: Set<UUID> { Set((open.objectEnumerator()?.allObjects ?? []).compactMap { $0 as? ChatSession }.flatMap { [$0.conversation.id, $0.vaultID].compactMap { $0 } }) }

    func session(for c: Conversation) -> ChatSession {
        if let s = open.object(forKey: c.id as NSUUID) { return s }
        let s = ChatSession(conversation: c, captureData: history.capture(c.id), isSaved: true, settings: settings, history: history)
        open.setObject(s, forKey: c.id as NSUUID)
        return s
    }

    /// Nil if the vault is locked.
    func locked(_ id: UUID) -> ChatSession? {
        guard history.vault.isOpen else { return nil }
        if let s = open.object(forKey: id as NSUUID) { return s }
        guard let bundle = history.vault.open(id) else { return nil }
        let s = ChatSession(locked: bundle, settings: settings, history: history)
        open.setObject(s, forKey: id as NSUUID)
        return s
    }
}
