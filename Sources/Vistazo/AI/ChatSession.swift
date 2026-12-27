import AppKit

/// A live conversation about one capture. The chat panel and the history window share it.
@MainActor
final class ChatSession: ObservableObject {
    @Published private(set) var conversation: Conversation
    /// The answer being received, or nil.
    @Published private(set) var partial: String?
    @Published private(set) var error: String?
    /// The ChatGPT plan has no allowance left; the user can review it on OpenAI's page.
    @Published private(set) var reachedPlanLimit = false
    @Published var draft = ""

    let captureData: Data?
    let image: CGImage?
    private let settings: AppSettings
    private let history: HistoryStore
    private let client: AIClient
    private let key: (Provider) async throws -> String
    private var attachment: ImageAttachment?
    private var task: Task<Void, Never>?
    private var isSaved: Bool

    init(conversation: Conversation = Conversation(), captureData: Data?, isSaved: Bool = false, settings: AppSettings,
         history: HistoryStore, client: AIClient = AIClient(), key: @escaping (Provider) async throws -> String = Keychain.credential) {
        self.conversation = conversation
        self.captureData = captureData
        self.isSaved = isSaved
        image = captureData.flatMap(ImageFile.load)
        self.settings = settings
        self.history = history
        self.client = client
        self.key = key
    }

    var isAnswering: Bool { partial != nil }
    var canRetry: Bool { !isAnswering && conversation.messages.last?.role == .user }

    func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isAnswering else { return }
        // A question that got no answer is replaced, because the roles have to alternate.
        if conversation.messages.last?.role == .user { conversation.messages.removeLast() }
        append(ChatMessage(role: .user, text: text))
        answer()
    }

    func answer() {
        guard canRetry else { return }
        error = nil
        reachedPlanLimit = false
        guard let model = settings.currentModel else {
            error = String(localized: "Choose a model in Settings first.")
            return
        }
        partial = ""
        let messages = conversation.messages
        task = Task {
            var notice: ChatMessage.Notice?, stats: LocalStats?
            do {
                if attachment == nil { attachment = image.flatMap { ImageFile.attachment($0) } }
                guard let attachment else { throw AIError.badImage }
                let key = try await key(model.provider)
                for try await event in client.stream(model, key: key, messages: messages, image: attachment, conversation: conversation.id) {
                    switch event {
                    case .text(let t): partial? += t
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
            finish(model, notice, stats)
        }
    }

    func stop() { task?.cancel() }

    private func finish(_ model: AIModel, _ notice: ChatMessage.Notice?, _ stats: LocalStats?) {
        let text = partial ?? ""
        partial = nil
        // Keep what arrived even if it was cut short.
        if !text.isEmpty || notice == .refused {
            append(ChatMessage(role: .assistant, text: text, model: model, notice: notice, stats: stats))
        }
    }

    private func append(_ message: ChatMessage) {
        conversation.messages.append(message)
        conversation.updated = .now
        guard settings.keepHistory || isSaved else { return }
        // Deleted from the history while the answer was arriving: do not bring it back.
        if isSaved, !history.conversations.contains(where: { $0.id == conversation.id }) { return }
        do {
            try history.save(conversation, capture: isSaved ? nil : captureData)
            isSaved = true
        } catch {
            self.error = error.localizedDescription
        }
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

    func new(capture: Data) -> ChatSession {
        let s = ChatSession(captureData: capture, settings: settings, history: history)
        open.setObject(s, forKey: s.conversation.id as NSUUID)
        return s
    }

    func session(for c: Conversation) -> ChatSession {
        if let s = open.object(forKey: c.id as NSUUID) { return s }
        let s = ChatSession(conversation: c, captureData: history.capture(c.id), isSaved: true, settings: settings, history: history)
        open.setObject(s, forKey: c.id as NSUUID)
        return s
    }
}
