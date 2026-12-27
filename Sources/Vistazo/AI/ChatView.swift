import SwiftUI

struct ChatView: View {
    @ObservedObject var session: ChatSession
    @ObservedObject var settings: AppSettings
    var openSettings: () -> Void
    @FocusState private var focused: Bool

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
                        }
                        ForEach(session.conversation.messages) { MessageView(message: $0) }
                        if let partial = session.partial {
                            if partial.isEmpty {
                                HStack { ProgressView().controlSize(.small); Text("Thinking…").foregroundStyle(.secondary) }
                            } else {
                                MarkdownView(text: partial)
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
                .onChange(of: session.partial) { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: session.conversation.messages.count) { proxy.scrollTo("end", anchor: .bottom) }
                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
            }
            Divider()
            composer
        }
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
                TextField("Ask something else…", text: $session.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...6)
                    .focused($focused)
                    .onSubmit(send)
                HStack {
                    ModelPicker(settings: settings, local: .shared, openSettings: openSettings).fixedSize()
                    PlanNotice(settings: settings)
                    Spacer()
                    if session.isAnswering {
                        Button("Stop", systemImage: "stop.fill", action: session.stop)
                    } else {
                        Button("Send", systemImage: "arrow.up", action: send)
                            .disabled(session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .controlSize(.small)
            }
            .padding(12)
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

private struct MessageView: View {
    let message: ChatMessage

    var body: some View {
        if message.role == .user {
            Text(message.text).textSelection(.enabled)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if !message.text.isEmpty { MarkdownView(text: message.text) }
                if let notice = message.notice { Label(title(notice), systemImage: "info.circle").foregroundStyle(.orange).font(.caption) }
                HStack(spacing: 8) {
                    Text(message.model?.name ?? "")
                    if let s = message.stats {
                        Text("\(s.firstWord.formatted(.number.precision(.fractionLength(1)))) s to start · \(Int(s.tokensPerSecond.rounded())) tokens/s · \(s.memoryMB) MB")
                            .help("Time until the first word, writing speed and most memory used. The memory is already free.")
                    }
                    Button("Copy", systemImage: "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(message.text, forType: .string)
                    }
                    .buttonStyle(.borderless).labelStyle(.iconOnly).help("Copy answer")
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

/// Enough Markdown for chat answers: code blocks, headings, lists and inline styles.
struct MarkdownView: View {
    let text: String

    enum Block: Equatable { case text(String), heading(String), code(String) }

    static func parse(_ text: String) -> [Block] {
        var out: [Block] = [], lines: [String] = [], inCode = false
        func flush() {
            let joined = lines.joined(separator: "\n")
            lines = []
            if inCode { out.append(.code(joined)) }
            else if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                out.append(.text(joined.trimmingCharacters(in: .newlines)))
            }
        }
        for line in text.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                flush()
                inCode.toggle()
            } else if !inCode, let r = line.range(of: "^#{1,6} +", options: .regularExpression) {
                flush()
                out.append(.heading(String(line[r.upperBound...])))
            } else if !inCode, let r = line.range(of: "^\\s*[-*] +", options: .regularExpression) {
                let indent = line.prefix { $0 == " " }
                lines.append(indent + "• " + line[r.upperBound...])
            } else {
                lines.append(line)
            }
        }
        flush()
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(Self.parse(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let t): Text(Self.inline(t)).lineSpacing(2)
                case .heading(let t): Text(Self.inline(t)).font(.headline)
                case .code(let t):
                    ScrollView(.horizontal) { Text(t).font(.system(.callout, design: .monospaced)).padding(10) }
                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}
