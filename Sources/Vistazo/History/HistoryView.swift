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
    /// With its first question, the new one takes its place in the list.
    func follow(_ saved: [UUID]) {
        if isNew, let id = fresh?.conversation.id, saved.contains(id) { selection = [id] }
    }
}

struct HistoryView: View {
    @ObservedObject var history: HistoryStore
    @ObservedObject var settings: AppSettings
    let pool: SessionPool
    var takeCapture: ((ChatSession) -> Void)?
    var openSettings: () -> Void

    @State private var search = ""
    @StateObject var pick = HistoryPick()
    @State private var pendingDelete: Set<UUID> = []
    @State private var deletingAll = false
    @State private var deletionError: String?

    private var days: [(day: Date, items: [Conversation])] {
        let found = history.conversations.filter { search.isEmpty || $0.matches(search) }
        return Dictionary(grouping: found) { Calendar.current.startOfDay(for: $0.updated) }
            .map { ($0.key, $0.value) }.sorted { $0.day > $1.day }
    }

    private var session: ChatSession? {
        if pick.isNew { return pick.fresh }
        guard pick.selection.count == 1 else { return nil }
        return history.conversations.first { pick.selection.contains($0.id) }.map(pool.session)
    }

    var body: some View {
        // Searches every conversation, so once.
        let days = days
        NavigationSplitView {
            List(selection: $pick.selection) {
                ForEach(days, id: \.day) { day in
                    Section(Self.title(day.day)) {
                        ForEach(day.items) { Row(conversation: $0, history: history).tag($0.id) }
                    }
                }
            }
            .contextMenu(forSelectionType: UUID.self) { ids in
                Button("Delete", role: .destructive) { pendingDelete = ids }.disabled(ids.isEmpty)
            }
            .onDeleteCommand { pendingDelete = pick.selection }
            .safeAreaInset(edge: .bottom, spacing: 0) { if !history.conversations.isEmpty { retention } }
            .searchable(text: $search, placement: .sidebar, prompt: "Search questions and answers")
            .navigationSplitViewColumnWidth(min: 240, ideal: 290)
            .toolbar {
                // At the right end of the list.
                ToolbarItem { Spacer() }
                ToolbarItem {
                    Button("New Conversation", systemImage: "plus") {
                        search = ""
                        pick.start(pool)
                    }
                    .keyboardShortcut("n").help("New conversation (⌘N)")
                }
            }
            .overlay {
                if history.isLoading { ProgressView() } else if history.conversations.isEmpty {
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
        .confirmationDialog("Delete \(pendingDelete.count) conversations?", isPresented: Binding(
            get: { !pendingDelete.isEmpty }, set: { if !$0 { pendingDelete = [] } }
        )) {
            Button("Delete", role: .destructive) {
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
        } message: { Text("The captures and answers are erased from this Mac. This cannot be undone.") }
        .alert("Could not delete the entire history", isPresented: Binding(
            get: { deletionError != nil }, set: { if !$0 { deletionError = nil } }
        )) { Button("OK") {} } message: { Text(verbatim: deletionError ?? "") }
        .frame(minWidth: 720, minHeight: 440)
    }

    /// Captures often have private things, so how long they stay is in sight.
    private var retention: some View {
        HStack {
            let choices = Picker("Delete after", selection: $settings.historyDays) { RetentionChoices() }.fixedSize()
            ViewThatFits(in: .horizontal) { choices; choices.labelsHidden() }
                .disabled(!settings.keepHistory)
                .help("Conversations and their captures are deleted this long after the last message. Checked at launch and daily.")
            Spacer(minLength: 4)
            Button("Delete All…") { deletingAll = true }
        }
        .controlSize(.small)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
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
        @State private var thumbnail: CGImage?

        var body: some View {
            HStack(spacing: 10) {
                Group {
                    if let thumbnail { Image(decorative: thumbnail, scale: 2).resizable().scaledToFill() } else {
                        Color.secondary.opacity(0.15).overlay {
                            if conversation.withoutCapture == true { Image(systemName: "text.bubble").foregroundStyle(.secondary) }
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
                guard thumbnail == nil else { return }
                thumbnail = await history.thumbnail(conversation)
            }
        }
    }
}
