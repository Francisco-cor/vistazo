import SwiftUI

extension Tool {
    var symbol: String {
        switch self {
        case .region: "rectangle.dashed"
        case .move: "cursorarrow"
        case .pen: "pencil.and.scribble"
        case .highlighter: "highlighter"
        case .line: "line.diagonal"
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .pixelate: "checkerboard.rectangle"
        case .blur: "aqi.medium"
        case .text: "textformat"
        case .number: "1.circle.fill"
        case .eyedropper: "eyedropper"
        }
    }
    var title: LocalizedStringKey {
        switch self {
        case .region: "Adjust area"
        case .move: "Select and move"
        case .pen: "Pen"
        case .highlighter: "Highlighter"
        case .line: "Line"
        case .arrow: "Arrow"
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .pixelate: "Pixelate"
        case .blur: "Blur"
        case .text: "Text"
        case .number: "Number"
        case .eyedropper: "Copy a color"
        }
    }
}

extension InkColor {
    /// In the order of `palette`.
    static let names: [LocalizedStringKey] = ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Black", "White"]
}

/// Liquid Glass on macOS 26 and later, the classic HUD material on macOS 15.
struct BarBackground: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        if #available(macOS 26, *) {
            // The bars float over any picture, so tint the glass to keep the icons readable.
            content.glassEffect(.regular.tint(.black.opacity(0.45)), in: shape).environment(\.colorScheme, .dark)
        } else {
            content
                .background(.ultraThickMaterial, in: shape)
                .overlay(shape.strokeBorder(.white.opacity(0.15)))
                .environment(\.colorScheme, .dark)
        }
    }
}

private struct BarButtonStyle: ButtonStyle {
    var isOn = false
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isOn ? .white : .primary)
            .opacity(isEnabled ? 1 : 0.35)
            .background(
                isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.white.opacity(configuration.isPressed ? 0.25 : hovering && isEnabled ? 0.13 : 0)),
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

struct ToolsBar: View {
    @ObservedObject var model: EditorModel
    /// In two rows, for narrow windows.
    var isNarrow = false

    var body: some View {
        VStack(spacing: 6) {
            if isNarrow {
                HStack(spacing: 3) { history; tools(Tool.allCases.prefix(5)) }
                HStack(spacing: 3) { tools(Tool.allCases.dropFirst(5)) }
            } else {
                HStack(spacing: 3) {
                    history
                    Divider().frame(height: 22).padding(.horizontal, 4)
                    tools(Tool.allCases[...])
                }
            }
            if model.scan != .idle {
                Group {
                    switch model.scan {
                    case .idle: EmptyView()
                    case .running: Text("Checking locally…")
                    case .review: Text("Review black boxes before sharing. Undo with ⌘Z.")
                    case .noMatches: Text("No matches. Check manually before sharing.")
                    case .failed: Text("Scan failed. Check the image manually.")
                    case .changed: Text("Selection or drawing changed. Scan again.")
                    }
                }
                .font(.caption).frame(maxWidth: isNarrow ? 250 : 510).fixedSize(horizontal: false, vertical: true)
            }
            if let tool = model.styledTool { StyleRow(model: model, tool: tool) }
        }
        .padding(7)
        .modifier(BarBackground())
        .fixedSize()
    }

    @ViewBuilder private var history: some View {
        icon("shield.lefthalf.filled", "Hide sensitive text on this Mac", isOn: model.scan == .running) {
            model.hideSensitiveText()
        }
        .disabled(model.scan == .running || model.reading != nil)
        icon("arrow.uturn.backward", "Undo", action: model.undo).disabled(!model.document.canUndo)
        icon("arrow.uturn.forward", "Redo", action: model.redo).disabled(!model.document.canRedo)
    }
    private func tools(_ list: ArraySlice<Tool>) -> some View {
        ForEach(list) { tool in
            icon(tool.symbol, tool.title, key: tool.key, isOn: model.tool == tool) { model.tool = tool }
        }
    }

    private func icon(_ symbol: String, _ title: LocalizedStringKey, key: Character? = nil, isOn: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 16, weight: .medium)).frame(width: isNarrow ? 32 : 36, height: 34)
        }
        .buttonStyle(BarButtonStyle(isOn: isOn))
        .help(Text(title) + Text(verbatim: key.map { " (\($0.uppercased()))" } ?? ""))
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct StyleRow: View {
    @ObservedObject var model: EditorModel
    let tool: Tool

    var body: some View {
        HStack(spacing: 8) {
            if tool.usesColor {
                ForEach(Array(zip(InkColor.palette, InkColor.names)), id: \.0) { color, name in
                    Button { model.style.color = color } label: {
                        Circle().fill(Color(cgColor: color.cgColor))
                            .overlay(Circle().strokeBorder(.white.opacity(0.5)))
                            .frame(width: 18, height: 18)
                            .padding(3)
                            .overlay(Circle().strokeBorder(.white, lineWidth: model.style.color == color ? 2 : 0))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(name)
                    .accessibilityAddTraits(model.style.color == color ? .isSelected : [])
                }
            }
            Slider(value: $model.style.width, in: 1...20).frame(width: 130).controlSize(.small)
                .help("Size").accessibilityLabel("Size")
            if tool.canFill {
                Toggle("Fill", isOn: $model.style.filled).toggleStyle(.checkbox).font(.callout)
            }
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 2)
    }
}

struct ActionsBar: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var settings: AppSettings
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 2) {
                Text(model.pixelSize).font(.callout.monospacedDigit()).padding(.horizontal, 8)
                if !model.isAttaching {
                    Button(action: model.toggleAsking) { label("Ask AI", "sparkles") }
                        .buttonStyle(BarButtonStyle(isOn: model.isAsking))
                        .help("Ask a model about this capture (⌘↩). It stays open in every capture until you press it again.")
                }
                button("Save", "square.and.arrow.down", .save)
                button("Save As…", "folder", .saveAs)
                button("Copy", "doc.on.doc", .copy)
                extractButton
                if CaptureTranslation.isAvailable, !model.isAttaching { translateButton }
                Menu {
                    Button("Pin Capture (⌘P)", systemImage: "pin") { model.perform(.pin) }
                    Button("Share…") { model.perform(.share) }
                    Button("Open in Preview") { model.perform(.openInPreview) }
                } label: { label("Export", "square.and.arrow.up") }
                    .menuStyle(.button)
                    .buttonStyle(BarButtonStyle())
                    .fixedSize()
                if model.isAttaching {
                    Button { model.perform(.accept) } label: { label("Add to conversation", "plus.bubble") }
                        .buttonStyle(BarButtonStyle(isOn: true))
                } else {
                    button("Accept", "checkmark", .accept)
                }
                button("Cancel", "xmark", .cancel)
            }
            switch model.translationState {
            case .noText: note("No text to translate")
            case .needsLanguages: note("Download this language in Settings → Translation (⌘,)")
            case .failed: note("The text could not be translated")
            default: EmptyView()
            }
            if model.isAsking {
                askRow
            }
        }
        .padding(7)
        .modifier(BarBackground())
        .fixedSize()
    }

    private func note(_ text: LocalizedStringKey) -> some View { Text(text).font(.caption) }

    private var translateButton: some View {
        Button { model.perform(.translate) } label: {
            label("Translate", "translate").opacity(model.translationState == .working ? 0 : 1)
                .overlay { if model.translationState == .working { ProgressView().controlSize(.small) } }
        }
        .buttonStyle(BarButtonStyle(isOn: model.showsTranslation))
        .help("Translate the text on this Mac, or show the original again (⌘T)")
    }

    private var extractButton: some View {
        Button { model.perform(.extractText) } label: {
            // The label keeps its place, so that the bar does not change its width.
            label("Extract Text", "text.viewfinder").opacity(model.reading == nil ? 1 : 0).overlay {
                if let reading = model.reading {
                    HStack(spacing: 6) {
                        ReadingIcon(state: reading)
                        switch reading {
                        case .working: Text("Reading…")
                        case .done: Text("Copied")
                        case .nothing: Text("No text")
                        }
                    }
                    .font(.callout.weight(.medium))
                    .fixedSize()
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: model.reading)
        }
        .buttonStyle(BarButtonStyle(isOn: false))
        .allowsHitTesting(model.reading == nil)
    }

    @ViewBuilder private var askRow: some View {
        if settings.usableModels.isEmpty {
            HStack {
                Text("Connect an AI provider to ask about your captures.").font(.callout)
                Spacer()
                LocalDownloadMenu(local: .shared).fixedSize()
                Button("Open Settings") { model.perform(.openSettings) }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 3)
        } else {
            HStack(spacing: 8) {
                ModelPicker(settings: settings, local: .shared) { model.perform(.openSettings) }.fixedSize()
                HStack(spacing: 2) {
                    SearchToggle(settings: settings) { model.perform(.openSettings) }
                        .frame(width: 26, height: 26)
                    PrivacyButton(active: model.privateChat || !settings.keepHistory, locked: !settings.keepHistory, vault: settings.locksPrivateChats,
                                  setPrivate: model.setPrivateChat)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain).font(.system(size: 15))
                HStack(spacing: 7) {
                    let questions = settings.quickQuestions.filter(\.isReady)
                    if !questions.isEmpty {
                        Menu {
                            ForEach(questions) { quick in
                                Button { model.insert(quick); focused = true } label: { Text(verbatim: quick.title) }
                            }
                        } label: {
                            Image(systemName: "text.bubble").font(.system(size: 14))
                                .foregroundStyle(.secondary).frame(width: 20, height: 20)
                        }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .help("Quick Questions")
                        .accessibilityLabel("Quick Questions")
                        Divider().frame(height: 15)
                    }
                    TextField("Ask something about this capture…", text: $model.question, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(1...4)
                        .focused($focused)
                        .onSubmit { trimmed.isEmpty ? model.perform(.accept) : send() }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.system(size: 22)) }
                    .buttonStyle(.plain)
                    .disabled(trimmed.isEmpty)
                    .accessibilityLabel("Send")
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 2)
            // Without a delay the field asks for focus before it is in the window.
            .task {
                guard model.focusesQuestion else { return }
                model.focusesQuestion = false
                try? await Task.sleep(for: .milliseconds(60))
                focused = true
            }
        }
    }

    private var trimmed: String { model.question.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func send() { if !trimmed.isEmpty { model.perform(.ask(trimmed)) } }

    private func label(_ title: LocalizedStringKey, _ symbol: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
            Text(title).lineLimit(1).fixedSize()
        }
        .font(.callout.weight(.medium))
        .padding(.horizontal, 9)
        .frame(height: 30)
    }

    private func button(_ title: LocalizedStringKey, _ symbol: String, _ action: EditorAction) -> some View {
        Button { model.perform(action) } label: { label(title, symbol) }.buttonStyle(BarButtonStyle())
    }
}

/// For when there is no model to ask yet: a local one needs no account.
struct LocalDownloadMenu: View {
    @ObservedObject var local: LocalModels

    var body: some View {
        if !local.notInstalled.isEmpty {
            Menu { LocalDownloads(local: local) } label: {
                if let done = local.overallProgress {
                    Text("Downloading… \(LocalDownloads.percent(done))")
                } else {
                    Text("Download a local model")
                }
            }
        }
    }
}

/// The models of the catalog that are not on this Mac, as menu items.
struct LocalDownloads: View {
    static func percent(_ part: Double) -> String { part.formatted(.percent.precision(.fractionLength(0))) }
    @ObservedObject var local: LocalModels

    var body: some View {
        // The bigger ones are in the settings, with what they need.
        ForEach(local.notInstalled.filter { !$0.isBig }) { item in
            if let done = local.progress[item.id] {
                Button("Cancel \(item.name) (\(Self.percent(done)))") { local.cancel(item) }
            } else {
                Button { local.download(item) } label: { Text(verbatim: "\(item.name) · \(item.size)") }
            }
        }
    }
}
