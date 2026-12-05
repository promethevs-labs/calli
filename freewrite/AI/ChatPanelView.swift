import SwiftUI

/// The AI objects every window shares: keys, the model list and the chosen
/// model. Each writing window makes its own `ChatViewModel` with `makeChat()`,
/// so two windows never write into each other's conversation.
@MainActor
final class AIEnvironment {
    static let shared = AIEnvironment()

    let controller: AIController

    init() {
        controller = AIController.live()
    }

    func makeChat() -> ChatViewModel {
        ChatViewModel(
            controller: controller,
            store: ChatSessionStore(entriesDirectory: StorageLocation.entriesDirectory())
        )
    }
}

/// The chat beside an entry: saved turns, the reply being written, and a
/// field for follow-ups.
struct ChatPanelView: View {
    @ObservedObject var chat: ChatViewModel
    @ObservedObject var controller: AIController
    let palette: ThemePalette
    /// The entry's font, so replies read like the page they are about.
    let fontName: String
    /// The Bar setting; the panel's buttons follow it like the bottom bar does.
    let navStyle: NavStyle
    let onClose: () -> Void
    let onInputFocusChange: (Bool) -> Void

    @State private var draft = ""
    /// Whether the end of the transcript is on screen. New text only pulls the
    /// view down while it is, so reading back through the chat is left alone.
    @State private var isAtBottom = true
    @FocusState private var inputFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var primary: Color { palette.text.color }
    private var secondary: Color { palette.text.color.opacity(0.62) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            transcript
            Divider()
            composer
        }
        .background(palette.background.color)
        .onChange(of: inputFocused) { _, focused in
            onInputFocusChange(focused)
        }
        .onDisappear {
            onInputFocusChange(false)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                NavItemLabel(icon: "bubble.left", title: "Chat about this entry", style: navStyle)
                    .foregroundColor(primary)
                    .help(navStyle.showsTitle ? "" : "Chat about this entry")
                    .accessibilityLabel("Chat about this entry")
                if let model = chat.modelInUse ?? controller.selectedModel {
                    Text(model.name)
                        .font(.system(size: 11))
                        .foregroundColor(secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            PanelTextButton(icon: "plus.bubble", title: "New chat", style: navStyle, color: secondary, hoverColor: primary) {
                chat.newChat()
            }
            .disabled(chat.session?.visibleTurns.isEmpty ?? true)
            PanelTextButton(icon: "xmark", title: "Close", style: navStyle, color: secondary, hoverColor: primary, action: onClose)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // Lazy, so the marker at the end reports whether it is on screen.
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(chat.session?.visibleTurns ?? []) { turn in
                        turnView(turn)
                    }
                    if chat.isResponding {
                        if chat.streamingText.isEmpty {
                            ThinkingIndicator(color: secondary, animated: !reduceMotion)
                        } else {
                            ChatReplyText(text: chat.streamingText, fontName: fontName, color: primary)
                        }
                    }
                    if let failure = chat.failure {
                        failureView(failure)
                    }
                    if chat.hasUnsavedChanges {
                        Text("Couldn't save this chat to disk. Calli will try again with the next message.")
                            .font(.system(size: 11))
                            .foregroundColor(secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id("bottom")
                        .onAppear { isAtBottom = true }
                        .onDisappear { isAtBottom = false }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)
            .onChange(of: chat.streamingText) { _, _ in
                if isAtBottom {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
            .onChange(of: chat.session?.turns.count) { _, _ in
                // A new turn of the person's own always comes into view.
                if isAtBottom || chat.session?.turns.last?.role == .user {
                    scrollToBottom(proxy)
                }
            }
            .onChange(of: chat.failure) { _, _ in
                if isAtBottom {
                    scrollToBottom(proxy)
                }
            }
            .onChange(of: chat.session?.id) { _, _ in
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            .onAppear {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }

    @ViewBuilder
    private func turnView(_ turn: ChatTurn) -> some View {
        switch turn.role {
        case .user:
            HStack {
                Spacer(minLength: 32)
                Text(turn.text)
                    .font(.system(size: 13))
                    .foregroundColor(primary)
                    .textSelection(.enabled)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 10).fill(palette.chipSelected.color))
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 6) {
                ChatReplyText(text: turn.text, fontName: fontName, color: primary)
                if let caption = Self.caption(for: turn.note) {
                    Text(caption)
                        .font(.system(size: 11))
                        .foregroundColor(secondary)
                }
            }
        }
    }

    static func caption(for note: ChatTurn.Note?) -> String? {
        switch note {
        case .stopped: return "Stopped"
        case .cutOff: return "Cut off"
        case .lengthLimit: return "Reached the length limit"
        case .declined: return "Declined to go further"
        case nil: return nil
        }
    }

    private func failureView(_ failure: ChatViewModel.Failure) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(failure.message)
                .font(.system(size: 12))
                .foregroundColor(primary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                if failure.canRetry {
                    PanelTextButton(icon: "arrow.clockwise", title: "Try again", style: navStyle, color: secondary, hoverColor: primary) {
                        chat.retry()
                    }
                }
                if let alternate = failure.alternate {
                    // Keeps its label in every style: the provider's name is the point.
                    PanelTextButton(
                        icon: "arrow.left.arrow.right",
                        title: "Try with \(alternate.provider.label)",
                        style: navStyle.menuStyle,
                        color: secondary,
                        hoverColor: primary
                    ) {
                        chat.retry(using: alternate)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.gray.opacity(0.35), lineWidth: 0.5))
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Ask a follow-up", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundColor(primary)
                .lineLimit(1...5)
                .focused($inputFocused)
                .onSubmit(sendDraft)

            if chat.isResponding {
                PanelTextButton(icon: "stop.fill", title: "Stop", style: navStyle, color: secondary, hoverColor: primary) {
                    chat.stop()
                }
            } else {
                PanelTextButton(icon: "arrow.up", title: "Send", style: navStyle, color: secondary, hoverColor: primary, action: sendDraft)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func sendDraft() {
        guard !chat.isResponding else { return }
        let text = draft
        draft = ""
        chat.send(text)
    }
}

/// A reply drawn in the entry's font, with headings and inline markdown.
struct ChatReplyText: View {
    let text: String
    let fontName: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(ChatMarkdown.blocks(text)) { block in
                Text(block.text)
                    .font(.custom(fontName, size: block.isHeading ? 15 : 14))
                    .fontWeight(block.isHeading ? .semibold : .regular)
                    .lineSpacing(4)
                    .foregroundColor(color)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Three dots shown until the first words of a reply arrive.
struct ThinkingIndicator: View {
    let color: Color
    let animated: Bool
    @State private var phase = 0
    private let timer = Timer.publish(every: 0.4, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(color)
                    .frame(width: 5, height: 5)
                    .opacity(!animated || phase == index ? 1 : 0.3)
            }
        }
        .animation(animated ? .easeInOut(duration: 0.3) : nil, value: phase)
        .onReceive(timer) { _ in
            if animated { phase = (phase + 1) % 3 }
        }
        .accessibilityLabel("Thinking")
    }
}

struct PanelTextButton: View {
    let icon: String
    let title: String
    let style: NavStyle
    let color: Color
    let hoverColor: Color
    let action: () -> Void
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            NavItemLabel(icon: icon, title: title, style: style, size: 12)
                .foregroundColor(isHovering && isEnabled ? hoverColor : color)
                .opacity(isEnabled ? 1 : 0.45)
                .frame(minHeight: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(style.showsTitle ? "" : title)
        .accessibilityLabel(title)
        .onHover { hovering in
            isHovering = hovering
            if hovering {
                NSCursor.pointingHand.push()
            } else {
                NSCursor.pop()
            }
        }
    }
}

/// "Chat here" at the top of the Chat menu, shown once a key is set up and
/// the entry is long enough (or already has a chat). Without a key it points
/// to the Settings page instead.
struct ChatHereMenuItem: View {
    @ObservedObject var controller: AIController
    @ObservedObject var chat: ChatViewModel
    let entryFilename: String?
    let canStart: Bool
    let style: NavStyle
    let textColor: Color
    let action: () -> Void
    let onSetUp: () -> Void

    private var hasChat: Bool {
        entryFilename.map(chat.entriesWithChats.contains) ?? false
    }

    private var title: String? {
        guard entryFilename != nil else { return nil }
        if !controller.hasAnyKey { return "Chat here (add an API key)" }
        if hasChat { return "Continue chat" }
        return canStart ? "Chat here" : nil
    }

    var body: some View {
        if let title {
            Button(action: controller.hasAnyKey ? action : onSetUp) {
                NavItemLabel(icon: controller.hasAnyKey ? "text.bubble" : "key", title: title, style: style.menuStyle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // As the first item it takes keyboard focus when the menu opens;
            // the ring would draw as a stray line under it.
            .focusEffectDisabled()
            .foregroundColor(textColor)
            .onHover { hovering in
                if hovering {
                    NSCursor.pointingHand.push()
                } else {
                    NSCursor.pop()
                }
            }

            Divider()
        }
    }
}

/// A small mark in History on entries that have a saved chat.
struct ChatMark: View {
    @ObservedObject var chat: ChatViewModel
    let entryFilename: String

    var body: some View {
        if chat.entriesWithChats.contains(entryFilename) {
            Image(systemName: "bubble.left")
                .font(.system(size: 9))
                .foregroundColor(.secondary)
                .help("Has a chat")
                .accessibilityLabel("Has a chat")
        }
    }
}
