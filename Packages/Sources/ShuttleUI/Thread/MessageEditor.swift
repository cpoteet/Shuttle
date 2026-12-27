import ShuttleCore
import SwiftUI

/// Takes the place of a message's bubble while it is edited.
struct MessageEditor: View {
    let edit: MessageEdit
    let messageID: UUID
    let controller: SessionController
    let intake: AttachmentIntake?
    let skillNames: Set<String>

    private var model: SessionModel { controller.model }

    var body: some View {
        TrailingBubbleLayout {
            VStack(alignment: .leading, spacing: 8) {
                if !edit.draft.attachments.isEmpty || edit.draft.pendingIntakes > 0 {
                    AttachmentStrip(attachments: edit.draft.attachments, pendingCount: edit.draft.pendingIntakes) {
                        edit.draft.remove($0)
                    }
                }
                ComposerTextView(draft: edit.draft, text: edit.draft.text, skillNames: skillNames, placeholder: "",
                                 focusRequest: 1, onKey: handle, onPasteboard: paste, onSlash: { _ in })
                Hairline()
                notes
                buttons
            }
            .padding(.horizontal, UserBubble.padding.width)
            .padding(.vertical, 10)
            .background(ActivityPalette.card, in: ShuttleTheme.cardShape)
            .overlay(ShuttleTheme.cardShape.strokeBorder(ShuttleTheme.accent, lineWidth: 1.5))
        }
        .disabled(edit.isSending)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Edit message")
    }

    private var notes: some View {
        let files = controller.filesToUndo(from: messageID)
        return VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: MessageEditText.replaces(later: controller.messageCount(after: messageID)))
            let tasks = controller.tasksGoingOn
            if let running = MessageEditText.running(isReplying: model.isTurnRunning, tasks: tasks.count,
                                                     stopsSubagents: tasks.stopsSubagents) {
                Text(verbatim: running)
            }
            if !files.isEmpty {
                Toggle(isOn: Bindable(edit).undoesFiles) {
                    Text(verbatim: MessageEditText.undo(files: files.count)).foregroundStyle(ShuttleTheme.text)
                }
                .toggleStyle(.checkbox)
                .help(files.map { FilePaths.display($0, in: controller.request.folder) }.joined(separator: "\n"))
            }
            if let warning = edit.warning {
                Text(verbatim: MessageEditText.warning(warning, folder: controller.request.folder))
                    .foregroundStyle(ShuttleTheme.warning)
            }
            if let problem = edit.problem ?? edit.draft.notice {
                Text(verbatim: problem).foregroundStyle(ShuttleTheme.error)
            }
        }
        .font(.system(size: TypeSize.detail))
        .foregroundStyle(ShuttleTheme.secondaryText)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Spacer()
            if edit.isSending { ProgressView().controlSize(.small) }
            Button("Cancel", action: edit.cancel)
            Button(edit.warning == nil ? "Send" : "Send Anyway", action: send)
                .buttonStyle(.borderedProminent)
                .tint(ShuttleTheme.accent)
                .disabled(!edit.canSend)
        }
    }

    private func send() {
        Task { await edit.send(to: controller, intake: intake) }
    }

    private func handle(_ key: ComposerKey, isRepeat: Bool) -> Bool {
        switch key {
        case .send:
            if !isRepeat { send() }
            return true
        case .escape, .commandPeriod:
            if !isRepeat { edit.cancel() }
            return true
        case .up, .down, .right, .tab, .digit:
            return false
        }
    }

    private func paste(_ pasteboard: NSPasteboard, for use: ComposerPasteboard.Use) -> Bool {
        guard let intake else { return false }
        return edit.draft.take(pasteboard, for: use, intake: intake) { _ in }
    }
}
