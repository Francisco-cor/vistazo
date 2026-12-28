import SwiftUI

struct HistoryView: View {
    @ObservedObject var history: HistoryStore
    @ObservedObject var settings: AppSettings
    let pool: SessionPool
    var takeCapture: ((ChatSession) -> Void)?
    var openSettings: () -> Void

    @State private var search = ""
    @State private var selection: Set<UUID> = []
    @State private var pendingDelete: Set<UUID> = []

    private var days: [(day: Date, items: [Conversation])] {
        let found = history.conversations.filter { search.isEmpty || $0.matches(search) }
        return Dictionary(grouping: found) { Calendar.current.startOfDay(for: $0.updated) }
            .map { ($0.key, $0.value) }.sorted { $0.day > $1.day }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(days, id: \.day) { day in
                    Section(Self.title(day.day)) {
                        ForEach(day.items) { Row(conversation: $0, history: history).tag($0.id) }
                    }
                }
            }
            .contextMenu(forSelectionType: UUID.self) { ids in
                Button("Delete", role: .destructive) { pendingDelete = ids }.disabled(ids.isEmpty)
            }
            .onDeleteCommand { pendingDelete = selection }
            .searchable(text: $search, placement: .sidebar, prompt: "Search questions and answers")
            .navigationSplitViewColumnWidth(min: 240, ideal: 290)
            .overlay {
                if history.conversations.isEmpty {
                    ContentUnavailableView("No questions yet", systemImage: "sparkles",
                                           description: Text("Take a capture and press Ask AI, or start a conversation from the menu bar. Your questions will be kept here."))
                } else if days.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
        } detail: {
            if selection.count == 1, let c = history.conversations.first(where: { selection.contains($0.id) }) {
                let session = pool.session(for: c)
                ChatView(session: session, settings: settings, takeCapture: takeCapture.map { take in { take(session) } }, openSettings: openSettings).id(c.id)
            } else {
                ContentUnavailableView("Choose a conversation", systemImage: "bubble.left.and.text.bubble.right")
            }
        }
        .toolbar {
            Button("Delete", systemImage: "trash") { pendingDelete = selection }.disabled(selection.isEmpty)
        }
        .confirmationDialog("Delete \(pendingDelete.count) conversations?", isPresented: Binding(
            get: { !pendingDelete.isEmpty }, set: { if !$0 { pendingDelete = [] } }
        )) {
            Button("Delete", role: .destructive) {
                history.delete(pendingDelete)
                selection.subtract(pendingDelete)
                pendingDelete = []
            }
        } message: { Text("The captures and answers are erased from this Mac. This cannot be undone.") }
        .frame(minWidth: 720, minHeight: 440)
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
                guard thumbnail == nil, let data = history.cover(conversation) else { return }
                thumbnail = ImageFile.load(data).flatMap { ImageFile.resized($0, maxSide: 144) }
            }
        }
    }
}
