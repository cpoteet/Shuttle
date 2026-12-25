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
    private let flight: SendFlight?
    private let onNeedsFolder: (() -> Void)?
    private let onRoute: (CommandRoute) -> Void
    private let onExtraFolder: (URL) -> Void
    private let plus: Plus
    private let bar: Bar
    private let draft: ComposerDraft

    /// The row the arrow keys moved to; nil until they do.
    @State private var movedSelection: Int?
    @State private var tab = SlashTab.all
    /// The leading edges of the text and of the "/" in it, in the box's space.
    @State private var textLeading: CGFloat = 0
    @State private var slashLeading: CGFloat = 0
    @State private var spaceAbove: CGFloat = .infinity
    @State private var focusRequest = 0
    @State private var isDropTargeted = false
    @State private var textPlace = TextPlace()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.panelBack) private var panelBack

    /// `onRoute` hears every Send; on `.send` the message is already going, other routes are the caller's to act on.
    /// With `onNeedsFolder` a message stays in the box, and a Send asks for the folder instead.
    public init(controller: SessionController, catalog: EngineCatalog, intake: AttachmentIntake,
                drafts: ComposerDrafts, draftKey: String, approvalKeys: ApprovalKeyRouter? = nil,
                flight: SendFlight? = nil, onNeedsFolder: (() -> Void)? = nil,
                onRoute: @escaping (CommandRoute) -> Void, onExtraFolder: @escaping (URL) -> Void,
                @ViewBuilder plus: () -> Plus, @ViewBuilder bar: () -> Bar) {
        self.controller = controller
        self.catalog = catalog
        self.intake = intake
        self.draftKey = draftKey
        self.approvalKeys = approvalKeys
        self.flight = flight
        self.onNeedsFolder = onNeedsFolder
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
                    .font(.system(size: TypeSize.small))
                    .foregroundStyle(ShuttleTheme.error)
                    .padding(.horizontal, 4)
                    .padding(.top, 6)
                    .transition(.opacity)
            }
            bar
        }
        .frame(maxWidth: ComposerLook.maxWidth)
        .animation(Motion.quick.fade(), value: draft.notice)
        .onAppear { focusRequest += 1 }
        .onChange(of: draftKey) {
            show(.all)
            focusRequest += 1
        }
        .onChange(of: draft.text) {
            show(.all)
            // Many commands never reach the agent.
            if let first = draft.text.first(where: { !$0.isWhitespace }), first != "/" { controller.openAhead() }
        }
        .onChange(of: draft.focusRequests) { focusRequest += 1 }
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
                ComposerTextView(draft: draft, text: draft.text, skillNames: catalog.mentionableNames,
                                 placeholder: flight?.isUnderWay == true ? "" : Self.placeholder, focusRequest: focusRequest, onKey: handle,
                                 onPasteboard: paste, onSlash: { slashLeading = $0 })
                    .id(draftKey)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.frame(in: .named(ComposerLook.boxSpace)).minX
                    } action: { textLeading = $0 }
                    .onGeometryChange(for: CGRect.self) {
                        $0.frame(in: .named(ComposerLook.sessionSpace))
                    } action: { textPlace.frame = $0.insetBy(dx: 0, dy: ComposerTextView.verticalInset) }
            }
            sendButton
        }
        .padding(10)
        .background(ActivityPalette.card, in: ComposerLook.boxShape)
        .overlay(ComposerLook.boxShape.strokeBorder(isDropTargeted ? ShuttleTheme.accent : ShuttleTheme.hairline,
                                                    lineWidth: isDropTargeted ? 2 : 1))
        .shadow(color: .black.opacity(0.04), radius: 1, y: 1)
        .onDrop(of: [.fileURL, .image], isTargeted: $isDropTargeted, perform: drop)
        .coordinateSpace(.named(ComposerLook.boxSpace))
        .onGeometryChange(for: CGFloat.self) {
            $0.frame(in: .named(ComposerLook.sessionSpace)).minY
        } action: { spaceAbove = $0 }
        .opensAbove(gap: SlashListLayout.gap) {
            if let list = openList {
                SlashListLayout(slash: textLeading + slashLeading) {
                    SlashCompletionList(tabs: list.tabs, selection: selection(in: list),
                                        maxHeight: SlashListLayout.height(spaceAbove: spaceAbove), onTab: show) {
                        accept($0, for: list.token)
                    }
                }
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

    private var sendButton: some View {
        SendStopButton(showsStop: showsStop, isEnabled: showsStop || canSubmit, label: showsStop ? "Stop" : "Send",
                       help: showsStop ? "Stop (⌘.)" : nil) {
            if showsStop { stop() } else { submit() }
        }
        .background { if showsStop { stopShortcut } }
    }

    /// Its own button: the shortcut may outlast `showsStop` for a moment, and must never send.
    private var stopShortcut: some View {
        Button("Stop", action: stop)
            .keyboardShortcut(".", modifiers: .command)
            .focusable(false)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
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
        if let onNeedsFolder { return onNeedsFolder() }
        let controller = controller
        let onRoute = onRoute
        if SendFlight.flies(text: text, attachments: attachments.count, height: textPlace.frame.height,
                            reduceMotion: reduceMotion) {
            flight?.leave(text, from: textPlace.frame)
        } else {
            flight?.end()
        }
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

    private var openList: (token: SlashToken, tabs: SlashTabs)? {
        guard let token = draft.openToken else { return nil }
        let matches = SlashCompletion.matches(for: token, in: catalog.commands)
        return matches.isEmpty ? nil : (token, SlashTabs(matches, selected: tab))
    }

    private func selection(in list: (token: SlashToken, tabs: SlashTabs)) -> Int {
        movedSelection.map { min($0, list.tabs.shown.count - 1) }
            ?? SlashCompletion.firstChoice(list.tabs.shown, for: list.token)
    }

    private func show(_ tab: SlashTab) {
        self.tab = tab
        movedSelection = nil
    }

    /// After the start, nothing is left to pick once the name stands there in full, so Return sends.
    private func isFinished(_ token: SlashToken, as command: SlashCommand) -> Bool {
        !token.isAtStart && command.name == token.query
            && textAfter(token).first.map(SkillMentions.endsAName) ?? true
    }

    private func textAfter(_ token: SlashToken) -> String {
        (draft.text as NSString).substring(from: NSMaxRange(token.range))
    }

    private func accept(_ command: SlashCommand, for token: SlashToken) {
        let isWholeMessage = token.isAtStart && textAfter(token).allSatisfy(\.isWhitespace)
        complete(token, with: command)
        if isWholeMessage, command.argumentHint == nil { submit() }
    }

    private func complete(_ token: SlashToken, with command: SlashCommand) {
        draft.complete(token, with: command)
        focusRequest += 1
    }

    func handle(_ key: ComposerKey, isRepeat: Bool) -> Bool {
        if key == .send, isRepeat { return true }
        if key == .escape { return escape(isRepeat: isRepeat) }
        if let list = openList {
            let shown = list.tabs.shown
            let count = shown.count
            let current = selection(in: list)
            switch key {
            case .up:
                movedSelection = (current - 1 + count) % count
                return true
            case .down:
                movedSelection = (current + 1) % count
                return true
            case .right where NSMaxRange(list.token.range) < draft.text.utf16.count:
                return false
            case .tab, .right:
                complete(list.token, with: shown[current])
                return true
            case .send where isFinished(list.token, as: shown[current]):
                draft.closeListUntilTyping()
                submit()
                return true
            case .send:
                accept(shown[current], for: list.token)
                return true
            case .escape, .commandPeriod, .digit:
                break
            }
        }
        if isEmpty, let approvalKey = Self.approvalKey(for: key),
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
        case .escape, .up, .down, .right, .tab, .digit:
            return false
        }
    }

    /// A card gets the box's keys only while the box is empty.
    private var isEmpty: Bool { draft.isEmpty && draft.text.isEmpty }

    private func escape(isRepeat: Bool) -> Bool {
        let list = openList
        let isApprovalOpen = isEmpty && approvalKeys?.hasCard == true
        switch EscapeOrder.take(isListOpen: list != nil, isApprovalOpen: isApprovalOpen, isRepeat: isRepeat,
                                panelBack: panelBack) {
        case .closeList:
            if let list { draft.closeList(for: list.token) }
        case .approval:
            _ = approvalKeys?.handle(.cancel, isRepeat: isRepeat)
        case .panelBack, .nothing:
            break
        }
        return true
    }

    private static func approvalKey(for key: ComposerKey) -> ApprovalKey? {
        switch key {
        case .send: .confirm
        case .tab: .tab
        case .digit(let digit): .digit(digit)
        case .escape, .up, .down, .right, .commandPeriod: nil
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

/// Read only at a send, so a box that moves redraws nothing.
private final class TextPlace {
    var frame = CGRect.zero
}

extension MessageBox where Plus == ComposerAttachButton {
    public init(controller: SessionController, catalog: EngineCatalog, intake: AttachmentIntake,
                drafts: ComposerDrafts, draftKey: String, approvalKeys: ApprovalKeyRouter? = nil,
                flight: SendFlight? = nil,
                onRoute: @escaping (CommandRoute) -> Void, onExtraFolder: @escaping (URL) -> Void,
                @ViewBuilder bar: () -> Bar) {
        let draft = drafts.draft(for: draftKey)
        self.init(controller: controller, catalog: catalog, intake: intake, drafts: drafts, draftKey: draftKey,
                  approvalKeys: approvalKeys, flight: flight, onRoute: onRoute, onExtraFolder: onExtraFolder, plus: {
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
                .font(.symbol(15))
                .frame(width: ComposerLook.buttonSize, height: ComposerLook.buttonSize)
                .background(isOpen ? ComposerLook.pressedFill : ComposerLook.plusFill,
                            in: Circle())
                .contentShape(Circle())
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
