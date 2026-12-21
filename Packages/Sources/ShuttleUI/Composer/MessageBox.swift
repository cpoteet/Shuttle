// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/InputBarView.swift, Apache License 2.0. Changed: mockup layout, drafts per session, intake for paste and drop, command routing, Send/Stop, approval keys; queue, history, @-files, shortcuts and provider branches dropped.
import AppKit
import ShuttleCore
import SwiftUI
import UniformTypeIdentifiers

// See docs/notes/implementation-notes.md#composer
public struct MessageBox<Plus: View, Bar: View>: View {
    static var placeholder: String { "Ask for a change, or type / for commands" }

    private let controller: SessionController
    private let catalog: EngineCatalog
    private let intake: AttachmentIntake
    private let draftKey: String
    private let approvalKeys: ApprovalKeyRouter?
    private let onRoute: (CommandRoute) -> Void
    private let onExtraFolder: (URL) -> Void
    private let plus: Plus
    private let bar: Bar
    @Bindable private var draft: ComposerDraft

    /// The row the arrow keys moved to; nil until they do.
    @State private var movedSelection: Int?
    @State private var dismissedText: String?
    @State private var focusRequest = 0
    @State private var isDropTargeted = false

    /// `onRoute` hears every Send; on `.send` the message is already going, other routes are the caller's to act on.
    public init(controller: SessionController, catalog: EngineCatalog, intake: AttachmentIntake,
                drafts: ComposerDrafts, draftKey: String, approvalKeys: ApprovalKeyRouter? = nil,
                onRoute: @escaping (CommandRoute) -> Void, onExtraFolder: @escaping (URL) -> Void,
                @ViewBuilder plus: () -> Plus, @ViewBuilder bar: () -> Bar) {
        self.controller = controller
        self.catalog = catalog
        self.intake = intake
        self.draftKey = draftKey
        self.approvalKeys = approvalKeys
        self.onRoute = onRoute
        self.onExtraFolder = onExtraFolder
        self.plus = plus()
        self.bar = bar()
        draft = drafts.draft(for: draftKey)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            box
            if let notice = draft.notice {
                Text(notice)
                    .font(.system(size: 12))
                    .foregroundStyle(ShuttleTheme.error)
                    .padding(.horizontal, 4)
                    .padding(.top, 6)
                    .transition(.opacity)
            }
            bar
        }
        .frame(maxWidth: ComposerLook.maxWidth)
        .animation(.easeOut(duration: 0.15), value: draft.notice)
        .onAppear { focusRequest += 1 }
        .onChange(of: draftKey) {
            movedSelection = nil
            dismissedText = nil
            focusRequest += 1
        }
        .onChange(of: draft.text) { movedSelection = nil }
    }

    private var box: some View {
        HStack(alignment: .bottom, spacing: 8) {
            plus
            VStack(alignment: .leading, spacing: 4) {
                if !draft.attachments.isEmpty || draft.pendingIntakes > 0 {
                    AttachmentStrip(attachments: draft.attachments, pendingCount: draft.pendingIntakes) {
                        draft.remove($0)
                    }
                }
                ComposerTextView(text: $draft.text, placeholder: Self.placeholder, focusRequest: focusRequest,
                                 onKey: handle, onPasteboard: paste)
                    .id(draftKey)
            }
            sendButton
        }
        .padding(.vertical, 10)
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .background(Color(nsColor: .textBackgroundColor), in: ComposerLook.boxShape)
        .overlay(ComposerLook.boxShape.strokeBorder(isDropTargeted ? ShuttleTheme.accent : ShuttleTheme.hairline,
                                                    lineWidth: isDropTargeted ? 2 : 1))
        .shadow(color: .black.opacity(0.04), radius: 1, y: 1)
        .onDrop(of: [.fileURL, .image], isTargeted: $isDropTargeted, perform: drop)
        .coordinateSpace(.named(ComposerLook.boxSpace))
        .opensAbove(gap: 6) {
            let matches = completions
            if !matches.isEmpty {
                SlashCompletionList(commands: matches, selection: selection(in: matches), onPick: accept)
            }
        }
    }

    // MARK: - Send and Stop

    private var showsStop: Bool {
        controller.model.isTurnRunning && draft.isEmpty
    }

    private var canSubmit: Bool {
        controller.canSend && !draft.isEmpty && !draft.isSending && draft.pendingIntakes == 0
    }

    @ViewBuilder private var sendButton: some View {
        if showsStop {
            Button(action: stop) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 10))
            }
            .buttonStyle(ComposerSendButtonStyle())
            .keyboardShortcut(".", modifiers: .command)
            .help("Stop (⌘.)")
            .accessibilityLabel("Stop")
        } else {
            Button(action: submit) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(ComposerSendButtonStyle())
            .disabled(!canSubmit)
            .help("Send")
            .accessibilityLabel("Send")
        }
    }

    private func stop() {
        let controller = controller
        Task { await controller.interrupt() }
    }

    private func submit() {
        let draft = draft
        guard controller.canSend, !draft.isSending, draft.pendingIntakes == 0 else { return }
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let route = CommandRouting.route(text, in: catalog.commands + controller.bundledCatalog.commands)
        guard route == .send else {
            draft.text = ""
            onRoute(route)
            return
        }
        let attachments = draft.attachments
        guard !text.isEmpty || !attachments.isEmpty else { return }
        let controller = controller
        let onRoute = onRoute
        guard !attachments.isEmpty else {
            draft.consume(text: text, attachmentIDs: [])
            onRoute(.send)
            Task { await controller.send(text) }
            return
        }
        let intake = intake
        draft.isSending = true
        Task {
            let prepared = await Task.detached { intake.prepareForSend(attachments) }.value
            draft.isSending = false
            switch prepared {
            case .success(let ready):
                guard controller.canSend else { return }
                draft.consume(text: text, attachmentIDs: Set(attachments.map(\.id)))
                onRoute(.send)
                await controller.send(text, attachments: ready)
            case .failure(let problem):
                draft.show(problem.message)
            }
        }
    }

    // MARK: - Keys and completion

    private var completions: [SlashCommand] {
        guard dismissedText != draft.text else { return [] }
        return SlashCompletion.matches(draft.text, in: catalog.commands)
    }

    private func selection(in matches: [SlashCommand]) -> Int {
        movedSelection.map { min($0, matches.count - 1) } ?? SlashCompletion.firstChoice(matches, for: draft.text)
    }

    private func accept(_ command: SlashCommand) {
        complete(command)
        if command.argumentHint == nil { submit() }
    }

    private func complete(_ command: SlashCommand) {
        draft.text = command.argumentHint == nil ? "/" + command.name : "/\(command.name) "
        focusRequest += 1
    }

    private func handle(_ key: ComposerKey, isRepeat: Bool) -> Bool {
        let matches = completions
        if !matches.isEmpty {
            let current = selection(in: matches)
            switch key {
            case .up:
                movedSelection = (current - 1 + matches.count) % matches.count
                return true
            case .down:
                movedSelection = (current + 1) % matches.count
                return true
            case .tab, .right:
                complete(matches[current])
                return true
            case .send:
                accept(matches[current])
                return true
            case .escape:
                dismissedText = draft.text
                return true
            case .commandPeriod, .digit:
                break
            }
        }
        if draft.isEmpty, draft.text.isEmpty, let approvalKey = Self.approvalKey(for: key),
           approvalKeys?.handle(approvalKey, isRepeat: isRepeat) == true {
            return true
        }
        switch key {
        case .send:
            submit()
            return true
        case .commandPeriod:
            if controller.model.isTurnRunning { stop() }
            return true
        case .escape:
            return true
        case .up, .down, .right, .tab, .digit:
            return false
        }
    }

    private static func approvalKey(for key: ComposerKey) -> ApprovalKey? {
        switch key {
        case .send: .confirm
        case .escape: .cancel
        case .tab: .tab
        case .digit(let digit): .digit(digit)
        case .up, .down, .right, .commandPeriod: nil
        }
    }

    // MARK: - Paste and drop

    private func paste(_ pasteboard: NSPasteboard, for use: ComposerPasteboard.Use) -> Bool {
        draft.take(pasteboard, for: use, intake: intake, onExtraFolder: onExtraFolder)
    }

    func drop(_ providers: [NSItemProvider]) -> Bool {
        let draft = draft
        let intake = intake
        let onExtraFolder = onExtraFolder
        draft.pendingIntakes += 1
        Task {
            defer { draft.pendingIntakes -= 1 }
            var fileURLs: [URL] = []
            for provider in providers {
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    if let url = await Self.fileURL(from: provider) { fileURLs.append(url) }
                } else if let image = await Self.image(from: provider) {
                    await draft.add(imageData: image.data, typeIdentifier: image.typeIdentifier, intake: intake)
                }
            }
            await draft.add(fileURLs: fileURLs, intake: intake, onExtraFolder: onExtraFolder)
        }
        return true
    }

    private static func fileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
        }
    }

    private static func image(from provider: NSItemProvider) async -> (data: Data, typeIdentifier: String)? {
        guard let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true })
        else { return nil }
        let data: Data? = await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                continuation.resume(returning: data)
            }
        }
        return data.map { ($0, type) }
    }
}

extension MessageBox where Plus == ComposerAttachButton {
    public init(controller: SessionController, catalog: EngineCatalog, intake: AttachmentIntake,
                drafts: ComposerDrafts, draftKey: String, approvalKeys: ApprovalKeyRouter? = nil,
                onRoute: @escaping (CommandRoute) -> Void, onExtraFolder: @escaping (URL) -> Void,
                @ViewBuilder bar: () -> Bar) {
        let draft = drafts.draft(for: draftKey)
        self.init(controller: controller, catalog: catalog, intake: intake, drafts: drafts, draftKey: draftKey,
                  approvalKeys: approvalKeys, onRoute: onRoute, onExtraFolder: onExtraFolder, plus: {
                      ComposerAttachButton(draft: draft, intake: intake, onExtraFolder: onExtraFolder)
                  }, bar: bar)
    }
}

extension View {
    /// `content` grows upward from this view's top edge, `gap` above it, at this view's width.
    func opensAbove<Content: View>(gap: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        overlay(alignment: .topLeading) {
            Color.clear
                .frame(height: 0)
                .overlay(alignment: .bottomLeading) {
                    content()
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, gap)
                }
        }
    }
}

// MARK: - Buttons

public struct ComposerPlusButton: View {
    private let isOpen: Bool
    private let action: () -> Void

    public init(isOpen: Bool = false, action: @escaping () -> Void) {
        self.isOpen = isOpen
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 15))
                .frame(width: ComposerLook.buttonSize, height: ComposerLook.buttonSize)
                .background(isOpen ? ComposerLook.pressedFill : ComposerLook.plusFill,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add")
    }
}

public struct ComposerAttachButton: View {
    let draft: ComposerDraft
    let intake: AttachmentIntake
    let onExtraFolder: (URL) -> Void

    public var body: some View {
        ComposerPlusButton(action: choose)
            .help("Add files or photos")
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.begin { response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { await draft.add(fileURLs: urls, intake: intake, onExtraFolder: onExtraFolder) }
        }
    }
}

struct ComposerSendButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SendLook(configuration: configuration)
    }

    private struct SendLook: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .foregroundStyle(Color(nsColor: .textBackgroundColor))
                .frame(width: ComposerLook.buttonSize, height: ComposerLook.buttonSize)
                .background(Circle().fill(Color.primary.opacity(isEnabled ? 1 : 0.2)))
                .opacity(configuration.isPressed ? 0.8 : 1)
                .contentShape(Circle())
        }
    }
}
