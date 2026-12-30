import SwiftUI
// Its session is made for this use, although it does not say so to the compiler.
@preconcurrency import Translation

/// Where to translate to, and the languages of macOS that are ready for it.
struct TranslationSettings: View {
    @ObservedObject var settings: AppSettings
    @State private var languages: [Locale.Language] = []
    @State private var status: [String: LanguageAvailability.Status] = [:]
    /// The fast models are a separate download, since macOS 26.4.
    @State private var fast = Self.hasFast
    @State private var download: TranslationSession.Configuration?
    @State private var error: String?

    static var hasFast: Bool {
        #if compiler(>=6.4)
        if #available(macOS 26.4, *) { return true }
        #endif
        return false
    }

    private var target: Locale.Language {
        Locale.Language(identifier: settings.translationLanguage.isEmpty ? Locale.preferredLanguages.first ?? "en" : settings.translationLanguage)
    }

    var body: some View {
        Form {
            Section {
                Picker(selection: $settings.translationLanguage) {
                    Text("Language of this Mac").tag("")
                    ForEach(languages, id: \.minimalIdentifier) { Text(verbatim: Self.name($0)).tag($0.minimalIdentifier) }
                } label: { SettingLabel("Translate to", "translate", .blue) }
                if Self.hasFast {
                    Picker(selection: $fast) {
                        Text("Fast").tag(true)
                        Text("Best quality").tag(false)
                    } label: { SettingLabel("Languages for", "hare.fill", .orange) }
                }
            } footer: {
                SettingFooter("Press ⌘T in a capture. The text is read and translated on this Mac. Vistazo uses the fast languages when they are downloaded, and the others if not.")
            }
            Section {
                ForEach(languages.filter { !CaptureTranslation.isSame($0, target) }, id: \.minimalIdentifier) { language in
                    LabeledContent {
                        switch status[language.minimalIdentifier] {
                        case .installed: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Ready")
                        case .supported: Button("Download…") { start(language) }
                        case .unsupported: Text("Not available").foregroundStyle(.secondary)
                        default: ProgressView().controlSize(.small)
                        }
                    } label: { Text(verbatim: Self.name(language)) }
                }
            } footer: {
                if let error { Text(verbatim: error).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
        .task(id: "\(settings.translationLanguage) \(fast)") { await check() }
        .translationTask(download) { session in
            do { try await session.prepareTranslation() } catch is CancellationError {} catch { self.error = error.localizedDescription }
            await check()
        }
    }

    private func start(_ language: Locale.Language) {
        error = nil
        var next = TranslationSession.Configuration(source: language, target: target)
        #if compiler(>=6.4)
        if #available(macOS 26.4, *) { next = .init(source: language, target: target, preferredStrategy: fast ? .lowLatency : .highFidelity) }
        #endif
        // The same one again, after cancelling it, would not be a change.
        if next == download { download?.invalidate() } else { download = next }
    }

    private func check() async {
        var availability = LanguageAvailability()
        #if compiler(>=6.4)
        if #available(macOS 26.4, *) { availability = LanguageAvailability(preferredStrategy: fast ? .lowLatency : .highFidelity) }
        #endif
        // One of each: what is in the text says the language, not the country.
        var seen: Set<String> = []
        let all = await availability.supportedLanguages.sorted { $0.minimalIdentifier < $1.minimalIdentifier }.filter {
            seen.insert("\($0.languageCode?.identifier ?? "") \(Locale.Language(identifier: $0.maximalIdentifier).script?.identifier ?? "")").inserted
        }
        languages = all.sorted { Self.name($0).localizedCompare(Self.name($1)) == .orderedAscending }
        var found: [String: LanguageAvailability.Status] = [:]
        for language in all where !CaptureTranslation.isSame(language, target) {
            found[language.minimalIdentifier] = await availability.status(from: language, to: target)
            if Task.isCancelled { return }
        }
        status = found
    }

    static func name(_ language: Locale.Language) -> String {
        // The country only matters for how Chinese is written.
        let code = language.languageCode?.identifier ?? language.minimalIdentifier
        let id = code == "zh" ? "zh-" + (Locale.Language(identifier: language.maximalIdentifier).script?.identifier ?? "Hans") : code
        return Locale.current.localizedString(forIdentifier: id)?.localizedCapitalized ?? id
    }
}
