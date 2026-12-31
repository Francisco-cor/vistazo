import LocalAuthentication
import SwiftUI

/// What the history window shows: a conversation of the list, or a new one.
@MainActor
final class HistoryPick: ObservableObject {
    @Published var selection: Set<UUID> = [] { didSet { if !selection.isEmpty { isNew = false } } }
    @Published private(set) var fresh: ChatSession?
    @Published private(set) var isNew = false

    /// What was written in the last new one, if it was not sent, is still there.
    func start(_ pool: SessionPool) {
        if fresh?.conversation.messages.isEmpty != true { fresh = pool.new(capture: nil) }
        selection = []
        isNew = true
    }
    /// A new one that went to the vault is locked with the rest. What was not sent yet stays.
    func lock(keeping saved: Set<UUID>) {
        if fresh?.isLocked == true, fresh?.conversation.messages.isEmpty == false { (fresh, isNew) = (nil, false) }
        if !selection.isSubset(of: saved) { selection.formIntersection(saved) }
    }
    /// With its first question, the new one takes its place in the list.
    func follow(_ saved: [UUID]) {
        if isNew, let id = fresh?.conversation.id, saved.contains(id) { selection = [id] }
    }
}

struct HistoryView: View {
    @ObservedObject var history: HistoryStore
    @ObservedObject var vault: Vault
    @ObservedObject var settings: AppSettings
    let pool: SessionPool
    var takeCapture: ((ChatSession) -> Void)?
    var openSettings: () -> Void

    @State private var search = ""
    @StateObject var pick: HistoryPick

    init(history: HistoryStore, settings: AppSettings, pool: SessionPool, takeCapture: ((ChatSession) -> Void)? = nil, openSettings: @escaping () -> Void,
         pick: HistoryPick? = nil) {
        self.history = history
        self.settings = settings
        self.pool = pool
        self.takeCapture = takeCapture
        self.openSettings = openSettings
        vault = history.vault
        _pick = StateObject(wrappedValue: pick ?? HistoryPick())
    }

    @State private var pendingDelete: Set<UUID> = []
    @State private var deletingAll = false
    @State private var deletingPrivate = false
    @State private var unlockError: String?
    @State private var showsPrivate = false
    private var hasPrivate: Bool { vault.count > 0 || settings.locksPrivateChats }
    private var isPrivate: Bool { hasPrivate && showsPrivate }
    @State private var deletionError: String?

    private var days: [(day: Date, items: [Conversation])] {
        let found = history.conversations.filter { search.isEmpty || $0.matches(search) }
        return Dictionary(grouping: found) { Calendar.current.startOfDay(for: $0.updated) }
            .map { ($0.key, $0.value) }.sorted { $0.day > $1.day }
    }

    private var session: ChatSession? {
        if pick.isNew { return pick.fresh }
        guard pick.selection.count == 1, let id = pick.selection.first else { return nil }
        if vault.conversations.contains(where: { $0.id == id }) { return pool.locked(id) }
        return history.conversations.first { $0.id == id }.map(pool.session)
    }

    var body: some View {
        // Searches every conversation, so once.
        let days = days
        NavigationSplitView {
            List(selection: $pick.selection) {
                if isPrivate { privateList }
                ForEach(isPrivate ? [] : days, id: \.day) { day in
                    Section(Self.title(day.day)) {
                        ForEach(day.items) { Row(conversation: $0, history: history).tag($0.id) }
                    }
                }
            }
            .contextMenu(forSelectionType: UUID.self) { ids in
                Button("Delete", role: .destructive) { pendingDelete = ids }.disabled(ids.isEmpty)
            }
            .onDeleteCommand { pendingDelete = pick.selection }
            .safeAreaInset(edge: .top, spacing: 0) { if hasPrivate { scope } }
            .safeAreaInset(edge: .bottom, spacing: 0) { if !history.conversations.isEmpty || vault.count > 0 { retention } }
            .searchable(text: $search, placement: .sidebar, prompt: "Search questions and answers")
            .navigationSplitViewColumnWidth(min: 240, ideal: 290)
            .toolbar {
                // At the right end of the list.
                ToolbarItem { Spacer() }
                ToolbarItem {
                    Button("New Conversation", systemImage: "plus") {
                        search = ""
                        showsPrivate = false
                        pick.start(pool)
                    }
                    .keyboardShortcut("n").help("New conversation (⌘N)")
                }
            }
            .overlay {
                if isPrivate { emptyPrivate } else if history.isLoading { ProgressView() } else if history.conversations.isEmpty {
                    ContentUnavailableView("No questions yet", systemImage: "sparkles",
                                           description: Text("Take a capture and press Ask AI, or start a conversation from the menu bar. Your questions will be kept here."))
                } else if days.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
        } detail: {
            Group {
                if let session {
                    ChatView(session: session, settings: settings, takeCapture: takeCapture.map { take in { take(session) } }, openSettings: openSettings).id(session.conversation.id)
                } else {
                    ContentUnavailableView("Choose a conversation", systemImage: "bubble.left.and.text.bubble.right")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) { Divider().frame(maxWidth: .infinity).background(.bar, ignoresSafeAreaEdges: .top) }
        }
        .toolbar {
            Button("Delete", systemImage: "trash") { pendingDelete = pick.selection }.disabled(pick.selection.isEmpty)
        }
        .onChange(of: history.conversations.map(\.id)) { pick.follow($1) }
        .onChange(of: showsPrivate) {
            if !pick.isNew { pick.selection = [] }
            if isPrivate, vault.count > 0, !vault.isOpen { unlock() }
        }
        .onReceive(vault.didLock) { pick.lock(keeping: Set(history.conversations.map(\.id))) }
        .alert("The private conversations stay locked", isPresented: Binding(
            get: { unlockError != nil }, set: { if !$0 { unlockError = nil } }
        )) { Button("OK") {} } message: { Text(verbatim: unlockError ?? "") }
        .confirmationDialog("Delete \(pendingDelete.count) conversations?", isPresented: Binding(
            get: { !pendingDelete.isEmpty }, set: { if !$0 { pendingDelete = [] } }
        )) {
            Button("Delete", role: .destructive) {
                vault.delete(pendingDelete)
                history.delete(pendingDelete)
                pick.selection.subtract(pendingDelete)
                pendingDelete = []
            }
        } message: { Text("The captures and answers are erased from this Mac. This cannot be undone.") }
        .confirmationDialog("Delete the whole history?", isPresented: $deletingAll) {
            Button("Delete All", role: .destructive) {
                do { try history.deleteAll() } catch { deletionError = error.localizedDescription }
                pick.selection = []
            }
        } message: { Text("The captures and answers are erased from this Mac, also the locked ones. This cannot be undone.") }
        .confirmationDialog("Delete all the private conversations?", isPresented: $deletingPrivate) {
            Button("Delete All", role: .destructive) {
                do { try vault.deleteAll() } catch { deletionError = error.localizedDescription }
                pick.selection = []
            }
        } message: { Text("The rest of the history stays. This cannot be undone.") }
        .alert("Could not delete the entire history", isPresented: Binding(
            get: { deletionError != nil }, set: { if !$0 { deletionError = nil } }
        )) { Button("OK") {} } message: { Text(verbatim: deletionError ?? "") }
        .frame(minWidth: 720, minHeight: 440)
    }

    /// The private conversations have a list of their own, behind Touch ID or the password.
    private var scope: some View {
        Picker("Conversations", selection: $showsPrivate) {
            Text("History").tag(false)
            Text("Private").tag(true)
        }
        .pickerStyle(.segmented).labelsHidden()
        .frame(maxWidth: .infinity)
        .overlay(alignment: .trailing) {
            if isPrivate, vault.isOpen {
                Button("Lock", systemImage: "lock.open") { vault.lock() }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.tertiary).help("Lock the private conversations")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
    }

    @ViewBuilder private var privateList: some View {
        ForEach(vault.conversations.filter { search.isEmpty || $0.matches(search) }) { Row(conversation: $0, history: history, isLocked: true).tag($0.id) }
        if vault.unreadable > 0 { Text("\(vault.unreadable) cannot be opened on this Mac").font(.caption).foregroundStyle(.secondary) }
    }

    @ViewBuilder private var emptyPrivate: some View {
        if vault.count == 0 {
            ContentUnavailableView("No private conversations", systemImage: "lock", description: Text("Press the eye beside the question to make a conversation private."))
        } else if !vault.isOpen {
            VStack(spacing: 10) {
                Image(systemName: "lock").font(.title2).foregroundStyle(.tertiary)
                Text("\(vault.count) saved").foregroundStyle(.secondary)
                Button("Unlock…", action: unlock)
            }
        } else if !search.isEmpty, !vault.conversations.contains(where: { $0.matches(search) }) {
            ContentUnavailableView.search(text: search)
        }
    }

    private func unlock() {
        Task {
            do { try await vault.unlock() } catch let error as LAError where [.userCancel, .appCancel, .systemCancel].contains(error.code) {
            } catch { unlockError = error.localizedDescription }
        }
    }

    /// Captures often have private things, so how long they stay is in sight.
    private var retention: some View {
        HStack {
            let choices = Picker("Delete after", selection: $settings.historyDays) { RetentionChoices() }.fixedSize()
            ViewThatFits(in: .horizontal) { choices; choices.labelsHidden() }
                .disabled(!settings.keepHistory)
                .help("Conversations and their captures are deleted this long after the last message. Checked at launch and daily.")
            Spacer(minLength: 4)
            Button("Delete All…") { if isPrivate { deletingPrivate = true } else { deletingAll = true } }.disabled(isPrivate && vault.count == 0)
        }
        .controlSize(.small)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    /// For the pictures of the tests.
    func showingPrivate() -> Self {
        var copy = self
        copy._showsPrivate = State(initialValue: true)
        return copy
    }

    var window: NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: self))
        window.title = String(localized: "History")
        window.styleMask.insert(.fullSizeContentView)
        // The system starts the background of the title two points before the line between the columns,
        // so the view draws its own.
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.setContentSize(CGSize(width: 900, height: 600))
        return window
    }

    private static func title(_ day: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .full
        f.doesRelativeDateFormatting = true
        return f.string(from: day)
    }

    private struct Row: View {
        let conversation: Conversation
        let history: HistoryStore
        var isLocked = false
        @State private var thumbnail: CGImage?

        var body: some View {
            HStack(spacing: 10) {
                Group {
                    if let thumbnail { Image(decorative: thumbnail, scale: 2).resizable().scaledToFill() } else {
                        Color.secondary.opacity(0.15).overlay {
                            if isLocked { Image(systemName: "lock").font(.caption).foregroundStyle(.tertiary) } else if conversation.withoutCapture == true { Image(systemName: "text.bubble").foregroundStyle(.secondary) }
                        }
                    }
                }
                .frame(width: 48, height: 34).clipShape(RoundedRectangle(cornerRadius: 5))
                VStack(alignment: .leading, spacing: 2) {
                    Text(conversation.title).lineLimit(1)
                    HStack(spacing: 4) {
                        Text(conversation.updated, style: .time)
                        if let name = conversation.messages.last(where: { $0.model != nil })?.model?.name { Text("· \(name)").lineLimit(1) }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)
            .task(id: conversation.id) {
                guard thumbnail == nil, !isLocked else { return }
                thumbnail = await history.thumbnail(conversation)
            }
        }
    }
}
