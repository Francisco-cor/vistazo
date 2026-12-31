import SwiftUI
import WebKit
import UniformTypeIdentifiers

struct ChatView: View {
    @ObservedObject var session: ChatSession
    @ObservedObject var settings: AppSettings
    /// Takes another capture for this conversation.
    var takeCapture: (() -> Void)?
    /// The picture shown in large.
    @State var viewing: Viewing?
    var openSettings: () -> Void
    @FocusState private var focused: Bool
    @State private var isDropTarget = false

    struct Viewing {
        var image: CGImage
        /// Only the ones not sent yet have it, and can be edited.
        var pendingID: String?
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let image = session.image {
                            Image(decorative: image, scale: 2).resizable().scaledToFit()
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                                .frame(maxWidth: .infinity, maxHeight: 170)
                                .accessibilityLabel("Capture")
                                .opens { viewing = Viewing(image: image) }
                        }
                        ForEach(session.conversation.messages) { MessageView(message: $0, pictures: ($0.images ?? []).compactMap(session.picture), google: session.google[$0.id]) { viewing = Viewing(image: $0) } }
                        if let partial = session.partial {
                            if !partial.isEmpty { MarkdownView(text: partial) }
                            if let search = session.search {
                                HStack {
                                    Image(systemName: "globe").symbolEffect(.pulse)
                                    if let query = search.query { Text("Searching the web: \(query)").lineLimit(2) } else { Text("Searching the web…") }
                                }
                                .foregroundStyle(.secondary)
                            } else if partial.isEmpty {
                                HStack { ProgressView().controlSize(.small); Text("Thinking…").foregroundStyle(.secondary) }
                            }
                        }
                        if let error = session.error {
                            HStack(alignment: .firstTextBaseline) {
                                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red).textSelection(.enabled)
                                Spacer()
                                if session.reachedPlanLimit { Link("Manage usage", destination: ChatGPTAccount.usagePage).buttonStyle(.borderedProminent) }
                                if session.canRetry { Button("Retry", action: session.answer) }
                            }
                            .font(.callout)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(16)
                }
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .onChange(of: session.partial) { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: session.conversation.messages.count) { proxy.scrollTo("end", anchor: .bottom) }
            }
            composer
        }
        .overlay {
            if session.conversation.messages.isEmpty, session.image == nil {
                ContentUnavailableView("What do you want to know?", systemImage: "text.bubble",
                                       description: Text("Write your question. Images are optional."))
                    .allowsHitTesting(false)
            }
        }
        // The answers may have links from anywhere.
        .environment(\.openURL, OpenURLAction { $0.isWeb ? .systemAction : .discarded })
        .allowsHitTesting(viewing == nil)
        .accessibilityHidden(viewing != nil)
        .overlay {
            if let viewing {
                PictureViewer(image: viewing.image, settings: settings,
                              onEdit: viewing.pendingID.map { id in { session.replace(id, with: $0) } },
                              onClose: { self.viewing = nil; focused = true })
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: viewing == nil)
        .background(PictureCatcher { data in Task { await session.attach(files: data) } })
        .onDrop(of: [.fileURL, .image], isTargeted: $isDropTarget, perform: drop)
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: 3).padding(4).allowsHitTesting(false)
            }
        }
    }

    private func drop(_ items: [NSItemProvider]) -> Bool {
        for item in items {
            if item.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = item.loadObject(ofClass: URL.self) { url, _ in add(url.flatMap { try? Data(contentsOf: $0) }) }
            } else {
                item.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in add(data) }
            }
        }
        return true
    }

    private nonisolated func add(_ data: Data?) {
        // Empty data is reported as a picture that could not be prepared.
        Task { @MainActor in await session.attach(files: [data ?? Data()]) }
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        let files = panel.urls.map { (try? Data(contentsOf: $0)) ?? Data() }
        Task { await session.attach(files: files) }
    }

    @ViewBuilder private var composer: some View {
        if settings.usableModels.isEmpty {
            HStack {
                Text("Connect a provider to keep asking.").foregroundStyle(.secondary)
                Spacer()
                LocalDownloadMenu(local: .shared).fixedSize()
                Button("Open Settings", action: openSettings)
            }
            .padding(12)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if !session.pending.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(session.pending) { p in
                                Thumbnail(image: p.image, side: 56)
                                    .opens { viewing = Viewing(image: p.image, pendingID: p.id) }
                                    .help("Click to enlarge or edit")
                                    .overlay(alignment: .topTrailing) {
                                        Button("Remove image", systemImage: "xmark.circle.fill") { session.detach(p.id) }
                                            .labelStyle(.iconOnly).buttonStyle(.plain).symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, .black.opacity(0.7)).padding(3)
                                    }
                            }
                        }
                    }
                }
                TextField(session.conversation.messages.isEmpty ? "Write your question…" : "Ask something else…", text: $session.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...6)
                    .focused($focused)
                    .onSubmit(send)
                    .padding(.horizontal, 6).padding(.vertical, 4)
                HStack(spacing: 2) {
                    Group {
                        if let takeCapture {
                            Button("New capture", systemImage: "camera.viewfinder", action: takeCapture)
                                .help("Take another capture for this conversation")
                        }
                        Button("Add images", systemImage: "photo", action: chooseFiles)
                            .help("Add images from your files. You can also paste them or drag them here.")
                    }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
                    .disabled(!session.canAttach)
                    Divider().frame(height: 14).padding(.horizontal, 4)
                    SearchToggle(settings: settings, openSettings: openSettings)
                    PrivacyButton(active: !session.savesHistory, locked: session.hasPrivateTurns || !settings.keepHistory, vault: session.hasPrivateTurns ? session.isLocked : settings.locksPrivateChats,
                                  setPrivate: session.setPrivate)
                    Spacer(minLength: 4)
                    ModelPicker(settings: settings, local: .shared, compact: true, openSettings: openSettings)
                        .padding(.trailing, 5)
                    if session.isAnswering {
                        Button("Stop", systemImage: "stop.fill", action: session.stop)
                            .buttonStyle(SubmitStyle()).help("Stop")
                    } else {
                        Button("Send", systemImage: "arrow.up", action: send)
                            .buttonStyle(SubmitStyle()).help("Send")
                            .disabled(session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .buttonStyle(ComposerIconStyle())
            }
            .padding(8)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.separator))
            .padding(10)
            .onAppear { focused = true }
        }
    }

    private func send() {
        guard !session.isAnswering else { return }
        let text = session.draft
        session.draft = ""
        session.send(text)
    }
}

private struct ComposerIconStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .medium))
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
            .background(Color.primary.opacity(configuration.isPressed ? 0.15 : hovering && enabled ? 0.08 : 0),
                        in: RoundedRectangle(cornerRadius: 7))
            .opacity(enabled ? 1 : 0.6)
            .onHover { hovering = $0 }
    }
}

private struct SubmitStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.labelStyle(.iconOnly)
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(enabled ? Color.white : Color.secondary)
            .frame(width: 28, height: 28)
            .background(enabled ? Color.accentColor : Color.primary.opacity(0.09), in: Circle())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

private extension View {
    func opens(_ action: @escaping () -> Void) -> some View {
        contentShape(Rectangle()).onTapGesture(perform: action).pointerStyle(.zoomIn)
            .accessibilityAddTraits(.isButton).accessibilityAction(.default, action)
    }
}

private struct Thumbnail: View {
    let image: CGImage
    let side: CGFloat

    var body: some View {
        Image(decorative: image, scale: 1).resizable().scaledToFill()
            .frame(width: side * 1.35, height: side)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.separator))
            .accessibilityLabel("Image")
    }
}

/// Takes ⌘V when what was copied is a picture.
private struct PictureCatcher: NSViewRepresentable {
    var onPaste: ([Data]) -> Void

    final class Catcher: NSView {
        var onPaste: ([Data]) -> Void = { _ in }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.type == .keyDown, event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
                  event.charactersIgnoringModifiers?.lowercased() == "v", NSPasteboard.general.hasOnlyPictures else { return false }
            onPaste(NSPasteboard.general.pictures)
            return true
        }
    }
    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) { view.onPaste = onPaste }
}

private struct MessageView: View {
    let message: ChatMessage
    var pictures: [ChatSession.Picture] = []
    var google: ChatSession.GoogleResults?
    var open: (CGImage) -> Void = { _ in }

    var body: some View {
        if message.role == .user {
            VStack(alignment: .trailing, spacing: 6) {
                ForEach(pictures) { p in
                    Image(decorative: p.image, scale: 2).resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                        .frame(maxWidth: 260, maxHeight: 130, alignment: .trailing)
                        .accessibilityLabel("Image")
                        .opens { open(p.image) }
                }
                Text(message.text).textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if !message.text.isEmpty { MarkdownView(text: message.text) }
                let sources = message.sources ?? google?.sources ?? []
                if !sources.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(sources) { s in
                                Link(destination: s.url) {
                                    Text(verbatim: s.label).lineLimit(1).padding(.horizontal, 8).padding(.vertical, 3)
                                        .background(.quaternary.opacity(0.6), in: Capsule())
                                }
                                .help(Text(verbatim: s.title))
                            }
                        }
                    }
                    .font(.caption)
                    .accessibilityLabel("Sources")
                }
                if let html = google?.suggestions { SearchSuggestions(html: html).frame(height: 56) }
                if message.stats?.leftOut != nil {
                    Text("The oldest messages did not fit and the model did not see them.").font(.caption).foregroundStyle(.secondary)
                }
                if let notice = message.notice { Label(title(notice), systemImage: "info.circle").foregroundStyle(.orange).font(.caption) }
                HStack(spacing: 8) {
                    Text(message.model?.name ?? "")
                    if let s = message.stats {
                        Text("\(s.firstWord.formatted(.number.precision(.fractionLength(1)))) s to start · \(Int(s.tokensPerSecond.rounded())) tokens/s · \(s.memoryMB) MB")
                            .help("Time until the first word, writing speed and most memory used. The memory is already free.")
                    }
                    CopyButton("Copy answer") { Markdown.copy(message.text) }.labelStyle(.iconOnly).help("Copy answer")
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func title(_ n: ChatMessage.Notice) -> LocalizedStringKey {
        switch n {
        case .truncated: "The answer reached the length limit."
        case .refused: "The provider's safety filter stopped the answer."
        case .stopped: "The answer was interrupted."
        }
    }
}

/// Same indicator before the first capture is sent and in the chat that follows.
struct PrivacyButton: View {
    let active: Bool
    let locked: Bool
    /// Private ones are kept, encrypted.
    var vault = false
    let setPrivate: (Bool) -> Void

    var body: some View {
        Button("Private conversation", systemImage: active ? vault ? "lock.fill" : "eye.slash.fill" : "eye") {
            setPrivate(!active)
        }
        .labelStyle(.iconOnly)
        .foregroundStyle(active ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        .accessibilityAddTraits(active ? .isSelected : [])
        .disabled(locked)
        .help(vault ? "Private conversation. It is saved encrypted, and only opens with Touch ID or your password. The selected provider still receives it."
              : locked ? "New messages in this chat won’t be saved"
                     : "Private conversation. Skip local history for new messages. The selected provider still receives them.")
    }
}

/// Lets the model search the web. Without a way to do it, it leads to where the key goes.
struct SearchToggle: View {
    @ObservedObject var settings: AppSettings
    var openSettings: () -> Void

    var body: some View {
        let isOn = settings.webSearch && settings.canSearch
        Button("Search the web", systemImage: "globe") {
            if settings.canSearch { settings.webSearch.toggle() } else {
                settings.webSearch = true
                openSettings()
            }
        }
        .labelStyle(.iconOnly)
        .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        .help(settings.canSearch ? "Search the web. Your provider or Brave may charge for each search."
                                 : "This model needs a Brave Search key to search the web. Click to add it.")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The piece of page that Google asks to show with what it found. Its links open in the browser.
private struct SearchSuggestions: NSViewRepresentable {
    let html: String

    final class Guard: NSObject, WKNavigationDelegate {
        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard action.navigationType == .linkActivated else { return action.request.url?.isWeb == true ? .cancel : .allow }
            if let url = action.request.url, url.isWeb { NSWorkspace.shared.open(url) }
            return .cancel
        }
    }
    func makeCoordinator() -> Guard { Guard() }
    func makeNSView(context: Context) -> WKWebView {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        c.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: c)
        view.navigationDelegate = context.coordinator
        view.underPageBackgroundColor = .clear
        view.loadHTMLString(html, baseURL: nil)
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
