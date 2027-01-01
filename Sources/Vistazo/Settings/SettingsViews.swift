import Carbon
import Combine
import ServiceManagement
import SwiftUI

struct GeneralSettings: View {
    @ObservedObject var settings: AppSettings
    /// Pauses the global shortcut while a new one is recorded.
    var setRecording: (Bool) -> Void

    @State private var canCapture = ScreenCapture.isAllowed
    @State private var conflict = false
    @State private var loginItem = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    private let tick = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section("Setup") {
                LabeledContent {
                    if canCapture { ok("Allowed") } else {
                        Button("Allow…") {
                            CGRequestScreenCaptureAccess()
                            ScreenCapture.openPrivacySettings()
                        }
                    }
                } label: { SettingLabel("Screen recording", "rectangle.dashed.badge.record", .red) }
                if !canCapture { note("macOS needs your permission before any app can capture the screen. Reopen Vistazo after allowing it.") }

                LabeledContent {
                    HStack {
                        ShortcutRecorder(shortcut: $settings.shortcut, setRecording: setRecording)
                        if settings.shortcut != .standard { Button("Use ⇧⌘2") { settings.shortcut = .standard } }
                    }
                } label: { SettingLabel("Shortcut", "keyboard", .gray) }
                LabeledContent {
                    if settings.conversationShortcutActive { Text(verbatim: Shortcut.conversation.label) }
                    else { Text("⇧⌘1 unavailable").foregroundStyle(.orange) }
                } label: { SettingLabel("New Conversation", "square.and.pencil", .blue) }
                if conflict {
                    HStack(alignment: .top) {
                        Label("macOS already uses this shortcut, so Vistazo will not receive it.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange).font(.callout)
                        Spacer()
                        Button("Keyboard Settings…", action: SystemShortcuts.openKeyboardSettings)
                    }
                }
                if !settings.captureShortcutActive, !conflict {
                    Label("macOS did not accept this shortcut. Choose another one.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).font(.callout)
                }
                Picker(selection: $settings.captureDelay) {
                    ForEach(AppSettings.captureDelays, id: \.self) { Text("\($0) seconds").tag($0) }
                } label: { SettingLabel("Delayed capture", "timer", .orange) }
                Toggle(isOn: $loginItem) { SettingLabel("Open at login", "power", .green) }.onChange(of: loginItem) { _, on in setLogin(on) }
                if let loginError { note(LocalizedStringKey(loginError)) }
            }
            Section("When you accept a capture") {
                Picker(selection: $settings.acceptAction) {
                    Text("Copy to the clipboard").tag(AcceptAction.copy)
                    Text("Save to the folder").tag(AcceptAction.save)
                    Text("Copy and save").tag(AcceptAction.both)
                } label: { SettingLabel("Accept (↩)", "checkmark", .blue) }
                LabeledContent {
                    HStack {
                        Text(settings.saveFolder.path(percentEncoded: false).replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Button("Choose…", action: chooseFolder)
                    }
                } label: { SettingLabel("Folder", "folder.fill", .cyan) }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: check)
        .onReceive(tick) { _ in check() }
        .onChange(of: settings.shortcut) { check() }
    }

    private func check() {
        canCapture = ScreenCapture.isAllowed
        conflict = SystemShortcuts.owns(settings.shortcut)
    }

    private func setLogin(_ on: Bool) {
        guard on != (SMAppService.mainApp.status == .enabled) else { return }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
            loginItem = !on
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url { settings.saveFolder = url }
    }

    private func ok(_ text: LocalizedStringKey) -> some View { Label(text, systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
    private func note(_ text: LocalizedStringKey) -> some View { Text(text).font(.callout).foregroundStyle(.secondary) }
}

/// The models on this Mac first, and below them the ones in the cloud.
struct ModelsSettings: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var local: LocalModels
    @State private var provider: Provider

    private static let cloud = Provider.allCases.filter { $0 != .local }

    @MainActor init(settings: AppSettings, local: LocalModels? = nil, provider: Provider? = nil) {
        self.settings = settings
        self.local = local ?? .shared
        _provider = State(initialValue: provider ?? Self.cloud.first { settings[$0].hasKey } ?? .openai)
    }

    var body: some View {
        Form {
            if local.offered.isEmpty {
                Section("On this Mac") { Text(AIError.noLocalHelper.localizedDescription).foregroundStyle(.secondary) }
            } else {
                LocalSection(settings: settings, local: local)
            }
            ReaderSection(settings: settings, local: local)
            Section {
                Picker(selection: $provider) {
                    let connected = Self.cloud.filter { settings[$0].hasKey }
                    if !connected.isEmpty { Section("Connected") { ForEach(connected) { Text($0.name).tag($0) } } }
                    Section("Not connected") {
                        ForEach(Self.cloud.filter { !connected.contains($0) }) { Text($0.name).tag($0) }
                    }
                } label: { SettingLabel("Provider", "cloud.fill", .blue) }
            } header: { Text("In the cloud") } footer: {
                VStack(alignment: .leading) {
                    SettingFooter("A capture is sent only when you press Send, straight from this Mac to the provider you chose.")
                    if provider != .chatgpt { SettingFooter("Your provider bills the use of the API.") }
                }
            }
            ProviderSection(settings: settings, provider: provider).id(provider)
            SearchSection(settings: settings)
        }
        .formStyle(.grouped)
    }
}

private struct ProviderSection: View {
    @ObservedObject var settings: AppSettings
    let provider: Provider
    @State private var isBusy = false
    @State private var error: String?
    @State private var filter = ""

    var body: some View {
        let state = settings[provider]
        if provider == .chatgpt {
            ChatGPTSection(settings: settings, refresh: refresh)
            if let error { Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled) }
        } else {
            keySection
        }
        Section {
            if state.available.count > 8 { TextField("Filter", text: $filter, prompt: Text("Filter models")).labelsHidden() }
            ForEach(state.available.filter { filter.isEmpty || $0.name.localizedStandardContains(filter) || $0.model.localizedStandardContains(filter) }) { model in
                Toggle(isOn: Binding(
                    get: { settings[provider].enabled.contains(model.id) },
                    set: { on in
                        if on { settings[provider].enabled.insert(model.id) } else { settings[provider].enabled.remove(model.id) }
                    }
                )) {
                    Text(model.name)
                    if model.name != model.model { Text(model.model).font(.caption).foregroundStyle(.secondary) }
                }
            }
        } header: {
            HStack {
                Text("Models in the Ask AI menu")
                Spacer()
                if isBusy { ProgressView().controlSize(.small) }
                Button("Refresh list") { Task { await refresh() } }.disabled(!state.hasKey || isBusy).controlSize(.small)
            }
        }
    }

    private var keySection: some View {
        KeySection(title: "API key", hasKey: settings[provider].hasKey, page: provider.keyPage) { key in
            // The list request also proves that the key works, before it replaces a good one.
            let models = try await AIClient().models(provider, key: key)
            try Keychain.write(key, for: provider.rawValue)
            settings[provider].hasKey = true
            settings.update(provider, available: models)
        } remove: {
            try Keychain.delete(provider.rawValue)
            settings[provider].hasKey = false
        } footer: {
            if let error { Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled) }
            if provider == .opencodeGo {
                SettingFooter("OpenCode Go is meant for coding agents, and OpenCode watches for other kinds of traffic. Check that this use suits your plan.")
            }
        }
    }

    private func refresh() async {
        isBusy = true
        defer { isBusy = false }
        error = nil
        do {
            let saved = try await Keychain.credential(provider)
            settings.update(provider, available: try await AIClient().models(provider, key: saved))
        } catch { self.error = error.localizedDescription }
    }
}

/// Where a key is pasted, checked and removed.
private struct KeySection<Footer: View>: View {
    let title: LocalizedStringKey
    let hasKey: Bool
    let page: URL
    /// Checks it and keeps it.
    let save: (String) async throws -> Void
    let remove: () throws -> Void
    @ViewBuilder let footer: Footer
    @State private var key = ""
    @State private var isBusy = false
    @State private var error: String?

    var body: some View {
        Section {
            if hasKey {
                LabeledContent {
                    Button("Remove", role: .destructive) {
                        do { try remove() } catch { self.error = error.localizedDescription }
                    }
                } label: { Label("Saved in the keychain", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
            }
            HStack {
                SecureField("API key", text: $key, prompt: Text(hasKey ? "Paste a new key to replace it" : "Paste your key"))
                    .labelsHidden().onSubmit(check)
                if isBusy { ProgressView().controlSize(.small) }
                Button("Save", action: check).disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isBusy)
            }
            Link("Get a key", destination: page)
            if let error { Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled) }
        } header: { Text(title) } footer: { footer }
    }

    private func check() {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !isBusy else { return }
        isBusy = true
        error = nil
        Task {
            defer { isBusy = false }
            do {
                try await save(value)
                key = ""
            } catch { self.error = error.localizedDescription }
        }
    }
}

/// For the models whose provider does not search.
struct SearchSection: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        KeySection(title: "Web search with Brave", hasKey: settings.hasSearchKey, page: BraveSearch.keyPage) { key in
            // There is no other way to know that it works than searching something.
            _ = try await BraveSearch(session: URLSession(configuration: .ephemeral)).pages("macOS", key: key, tokens: 1024)
            try Keychain.write(key, for: BraveSearch.account)
            settings.hasSearchKey = true
        } remove: {
            try Keychain.delete(BraveSearch.account)
            settings.hasSearchKey = false
        } footer: {
            SettingFooter("Only for OpenCode Go and the models on this Mac; the other providers have their own search. With a model on this Mac, your question goes to Brave, but not the capture. Turn the search on with the globe next to the model.")
        }
    }
}

struct LocalSection: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var local: LocalModels
    @State var showsMore = false

    var body: some View {
        // A big one moves up as soon as it is wanted.
        let more = local.offered.filter { $0.isBig && !local.installed.contains($0.id) && local.progress[$0.id] == nil && local.unfinished[$0.id] == nil }
        Section {
            ForEach(local.offered.filter { !more.contains($0) }, content: row)
            if !more.isEmpty {
                Button { withAnimation { showsMore.toggle() } } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text("Get more")
                            Text("Bigger models, for Macs with more memory").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary).rotationEffect(.degrees(showsMore ? 90 : 0))
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                if showsMore {
                    ForEach(LocalMac.sizes, id: \.self) { memory in
                        let group = more.filter { $0.memory == memory }
                        if !group.isEmpty {
                            Text("For Macs with \(memory) GB").font(.caption.bold()).foregroundStyle(.secondary)
                            ForEach(group, content: row)
                        }
                    }
                }
            }
            if let error = local.error { Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled) }
        } header: { Text("On this Mac") } footer: {
            VStack(alignment: .leading) {
                SettingFooter("The capture and the question do not leave this Mac. The model is loaded when you ask and leaves the memory when it finishes. If you turn on the web search, the question goes to Brave, but not the capture.")
                SettingFooter("They come from Hugging Face, and new versions of Vistazo add more. Small models make more mistakes than the ones from the providers.")
            }
        }
    }

    private func row(_ item: LocalModel) -> some View {
        LabeledContent {
            if let done = local.progress[item.id] {
                ProgressView(value: done).frame(width: 90)
                Button("Cancel") { local.cancel(item) }
            } else if local.installed.contains(item.id) {
                Toggle("Show in the menu", isOn: Binding(
                    get: { settings[.local].enabled.contains(item.model.id) },
                    set: { on in
                        if on { settings[.local].enabled.insert(item.model.id) } else { settings[.local].enabled.remove(item.model.id) }
                    }
                )).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                Button("Delete", systemImage: "trash", role: .destructive) { local.delete(item) }.labelStyle(.iconOnly)
            } else if local.unfinished[item.id] != nil {
                Button("Resume") { local.download(item) }
                Button("Delete", systemImage: "trash", role: .destructive) { local.discard(item) }.labelStyle(.iconOnly)
            } else {
                Button("Download") { local.download(item) }.disabled(LocalMac.current.fit(item) == .no)
            }
        } label: {
            Link(item.name, destination: item.page)
            let about = Text(verbatim: "\(item.size) · \(item.engine.name)")
            if item.isTested { about } else { about + Text(verbatim: " · ") + Text("Not tested yet") }
            if let had = local.unfinished[item.id] { Text("\(had.formatted(.byteCount(style: .file))) already downloaded") }
            memory(item)
        }
    }

    private func memory(_ item: LocalModel) -> Text {
        let mac = LocalMac.current, needed = LocalMac.gigabytes(item.needed()), gpu = LocalMac.gigabytes(mac.gpu)
        return switch mac.fit(item) {
        case .fits: Text("Needs about \(needed) of memory")
        case .tight: Text("Tight on this Mac: needs about \(needed) of its \(LocalMac.gigabytes(mac.memory))").foregroundStyle(.orange)
        case .withoutGPU: Text("Very slow on this Mac: needs about \(needed) and the GPU can use \(gpu)").foregroundStyle(.orange)
        case .no: Text("Does not fit in this Mac: needs about \(needed) and the GPU can use \(gpu)")
        }
    }
}

/// Which one extracts the text of the captures.
struct ReaderSection: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var local: LocalModels

    var body: some View {
        Section {
            ForEach(TextReader.allCases.filter { $0.model.map(local.readers.contains) ?? true }, content: row)
        } header: { Text("Extract Text") } footer: {
            SettingFooter("All of them read on this Mac, and nothing leaves it.")
        }
    }

    private func row(_ reader: TextReader) -> some View {
        let isChosen = settings.textReader.ready(local) == reader
        let isReady = reader.ready(local) == reader
        return LabeledContent {
            if let item = reader.model {
                if let done = local.progress[item.id] {
                    ProgressView(value: done).frame(width: 90)
                    Button("Cancel") { local.cancel(item) }
                } else if isReady {
                    Button("Delete", systemImage: "trash", role: .destructive) { local.delete(item) }.labelStyle(.iconOnly)
                } else {
                    // Whoever downloads it wants to use it, and it will be as soon as it is ready.
                    Button(local.unfinished[item.id] == nil ? "Download" : "Resume") { settings.textReader = reader; local.download(item) }
                }
            }
        } label: {
            Button { settings.textReader = reader } label: {
                HStack(spacing: 10) {
                    Image(systemName: isChosen ? "checkmark.circle.fill" : "circle").font(.title3)
                        .foregroundStyle(isChosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: reader.name)
                        Group {
                            switch reader {
                            case .vision: Text("Comes with macOS. The fastest, and good for most text.")
                            case .paddle: Text("Better with code, symbols and tables, but it does not know “¡”. \(reader.model!.size) and a 33 MB engine.")
                            case .miniCPM: Text("The most careful, but takes from 3 seconds to almost a minute. \(reader.model!.size).")
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!isReady)
            .accessibilityAddTraits(isChosen ? .isSelected : [])
        }
    }
}

/// Sign in with ChatGPT, following OpenAI's guidelines for apps that use the user's plan.
private struct ChatGPTSection: View {
    @ObservedObject var settings: AppSettings
    var refresh: () async -> Void
    @State private var email: String?
    @State private var hasAccount = false
    @State private var signingIn: Task<Void, Never>?
    @State private var error: String?
    @State private var welcome = false
    @AppStorage("chatGPTWelcomeShown") private var welcomeShown = false

    var body: some View {
        Section {
            if settings[.chatgpt].hasKey {
                LabeledContent {
                    Button("Sign Out", role: .destructive, action: signOut)
                } label: {
                    Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    if let email { Text(email) }
                }
                LabeledContent("Using ChatGPT plan") { Link("Manage usage", destination: ChatGPTAccount.usagePage) }
            } else if signingIn != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Finish signing in in your browser…")
                    Spacer()
                    Button("Cancel") { signingIn?.cancel() }
                }
            } else {
                HStack {
                    Button { signIn(newAccount: false) } label: {
                        Text("Continue with ChatGPT").font(.body.weight(.medium)).foregroundStyle(.white)
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(.black, in: Capsule()).overlay(Capsule().strokeBorder(.white.opacity(0.25)))
                    }
                    .buttonStyle(.plain)
                    if hasAccount { Button("Use another account") { signIn(newAccount: true) }.buttonStyle(.link) }
                }
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled) }
        } header: { Text("Use your ChatGPT plan") } footer: {
            SettingFooter("Questions use the allowance or credits of your ChatGPT plan instead of an API key. Vistazo does not see your ChatGPT conversations.")
        }
        .task(id: settings[.chatgpt].hasKey) {
            let record = await ChatGPTAccount.shared.record
            email = record.email
            hasAccount = record.clientID != nil
        }
        .onDisappear { signingIn?.cancel() }
        .alert("You're using your ChatGPT plan", isPresented: $welcome) {
            Button("Got it") {}
        } message: { Text("The questions you ask with these models use your ChatGPT plan. You can manage the usage in the ChatGPT settings.") }
    }

    private func signIn(newAccount: Bool) {
        error = nil
        signingIn = Task {
            defer { signingIn = nil }
            do {
                try await ChatGPTAccount.shared.signIn(newAccount: newAccount) { url in
                    DispatchQueue.main.async { NSWorkspace.shared.open(url) }
                }
                settings[.chatgpt].hasKey = true
                NSApp.activate()
                if !welcomeShown { welcome = true; welcomeShown = true }
                await refresh()
            } catch is CancellationError {
            } catch { self.error = error.localizedDescription }
        }
    }

    private func signOut() {
        error = nil
        settings[.chatgpt].hasKey = false
        Task {
            do {
                if try await !ChatGPTAccount.shared.signOut() {
                    error = String(localized: "Signed out on this Mac, but OpenAI did not confirm it. You can disconnect Vistazo in the ChatGPT settings.")
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct QuickQuestionSettings: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    ForEach($settings.quickQuestions) { $question in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                TextField("Menu title", text: $question.title).fontWeight(.medium)
                                Button("Delete", systemImage: "trash", role: .destructive) {
                                    let id = question.id
                                    settings.quickQuestions.removeAll { $0.id == id }
                                }.labelStyle(.iconOnly).buttonStyle(.borderless)
                            }
                            TextField("Question", text: $question.prompt, axis: .vertical)
                                .lineLimit(2...6)
                        }
                        .padding(.vertical, 4)
                    }
                } header: {
                    Text("Quick Questions")
                } footer: {
                    SettingFooter("Fill in both fields to show a question in Ask AI. You can edit it before sending.")
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Button("Add question", systemImage: "plus") {
                    settings.quickQuestions.insert(QuickQuestion(title: "", prompt: ""), at: 0)
                }
                Spacer()
                if settings.quickQuestions.isEmpty {
                    Button("Restore examples") { settings.quickQuestions = QuickQuestion.examples }
                }
            }.padding()
        }
    }
}

struct HistorySettings: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var history: HistoryStore
    @ObservedObject private var vault: Vault
    var openHistory: () -> Void
    @State private var confirming = false
    @State private var size = 0
    @State private var deletionError: String?

    init(settings: AppSettings, history: HistoryStore, openHistory: @escaping () -> Void) {
        self.settings = settings
        self.history = history
        self.openHistory = openHistory
        vault = history.vault
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $settings.keepHistory) { SettingLabel("Keep my questions and captures", "clock.fill", .blue) }
                Picker(selection: $settings.historyDays) { RetentionChoices() } label: { SettingLabel("Delete after", "calendar", .orange) }
                .disabled(!settings.keepHistory)
            } footer: {
                SettingFooter("History is stored on this Mac without its own encryption. Once you send a message with history off, the rest of that chat stays unsaved. Cleanup runs at launch and daily.")
            }
            Section {
                Picker(selection: $settings.privateChats) {
                    Text("Never save them").tag(AppSettings.PrivateChats.never)
                    Text("Save them locked").tag(AppSettings.PrivateChats.locked)
                } label: { SettingLabel("Private conversations", "lock.fill", .indigo) }
                .disabled(!settings.keepHistory || !history.vault.isAvailable)
            } footer: {
                SettingFooter("Locked ones are encrypted and open in the history with Touch ID or your password. Only this Mac can open them: if it is erased or replaced, they are lost.")
            }
            Section {
                LabeledContent {
                    Text(verbatim: (history.conversations.count + vault.count).formatted() + (size > 0 ? " · " + size.formatted(.byteCount(style: .file)) : ""))
                } label: { SettingLabel("Saved conversations", "bubble.left.and.bubble.right.fill", .green) }
                    .task(id: history.conversations) { await updateSize() }
                    .onChange(of: vault.count) { Task { await updateSize() } }
                HStack {
                    Button("Open History…", action: openHistory)
                    Button("Show in Finder") { NSWorkspace.shared.open(history.folder) }
                        .disabled(!FileManager.default.fileExists(atPath: history.folder.path))
                    Spacer()
                    Button("Delete All…", role: .destructive) { confirming = true }.disabled(history.conversations.isEmpty && vault.count == 0 && size == 0)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Delete the whole history?", isPresented: $confirming) {
            Button("Delete All", role: .destructive) {
                do { try history.deleteAll() }
                catch { deletionError = error.localizedDescription }
                Task { await updateSize() }
            }
        } message: { Text("The captures and answers are erased from this Mac, also the locked ones. This cannot be undone.") }
        .alert("Could not delete the entire history", isPresented: Binding(
            get: { deletionError != nil }, set: { if !$0 { deletionError = nil } }
        )) { Button("OK") {} } message: { Text(verbatim: deletionError ?? "") }
    }

    private func updateSize() async {
        let bytes = await Task.detached(priority: .utility) { [history] in history.size() }.value
        if !Task.isCancelled { size = bytes }
    }
}

/// After how many days a conversation and its captures are deleted.
struct RetentionChoices: View {
    var body: some View {
        Text("Never").tag(0)
        Text("1 day").tag(1)
        ForEach([7, 30, 90, 365], id: \.self) { Text("\($0) days").tag($0) }
    }
}

/// Click it and press the new combination.
struct ShortcutRecorder: View {
    @Binding var shortcut: Shortcut
    var setRecording: (Bool) -> Void
    @State private var monitor: Any?

    var body: some View {
        Button { monitor == nil ? start() : stop() } label: {
            Text(monitor == nil ? shortcut.label : String(localized: "Press the keys…")).frame(minWidth: 110)
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        setRecording(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop(); return nil }
            let map: [(NSEvent.ModifierFlags, Int)] = [(.command, cmdKey), (.control, controlKey), (.option, optionKey), (.shift, shiftKey)]
            let modifiers = map.filter { event.modifierFlags.contains($0.0) }.reduce(0) { $0 | $1.1 }
            // Shift alone would steal normal typing.
            guard modifiers & (cmdKey | controlKey | optionKey) != 0,
                  let key = event.characters(byApplyingModifiers: []), !key.isEmpty else { NSSound.beep(); return nil }
            shortcut = Shortcut(keyCode: UInt32(event.keyCode), modifiers: UInt32(modifiers), key: key)
            stop()
            return nil
        }
    }

    private func stop() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        setRecording(false)
    }
}
