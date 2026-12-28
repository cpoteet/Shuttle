import Foundation
import ShuttleCore

/// The message of a session that is open for editing; it outlives a look at another session.
@MainActor @Observable
public final class MessageEdit {
    public private(set) var messageID: UUID?
    private(set) var draft = ComposerDraft()
    private(set) var isSending = false
    private(set) var problem: String?

    @ObservationIgnored var onClose: () -> Void = {}

    public init() {}

    func begin(_ message: UserMessage) {
        guard !isSending else { return }
        messageID = message.id
        draft = ComposerDraft()
        draft.text = message.text
        draft.append(message.attachments)
        problem = nil
    }

    func cancel() {
        guard !isSending else { return }
        close()
    }

    private func close() {
        messageID = nil
        problem = nil
        onClose()
    }

    var canSend: Bool { !isSending && !draft.isEmpty && draft.pendingIntakes == 0 }

    func send(to controller: SessionController, intake: AttachmentIntake?) async {
        guard canSend, let messageID else { return }
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let commands = (controller.model.catalog?.commands ?? []) + controller.bundledCatalog.commands
        guard CommandRouting.route(text, in: commands) == .send else {
            problem = "Shuttle runs this command itself. Use it in the message box."
            return
        }
        isSending = true
        defer { isSending = false }
        problem = nil
        var attachments = draft.attachments
        if let intake, !attachments.isEmpty {
            let given = attachments
            switch await Task.detached(operation: { intake.prepareForSend(given) }).value {
            case .success(let ready): attachments = ready
            case .failure(let reason):
                problem = reason.message
                return
            }
        }
        switch await controller.resend(messageID, text: text, attachments: attachments) {
        case .sent: close()
        case .failed(let reason): problem = reason
        }
    }
}

nonisolated enum MessageEditText {
    static func replaces(later: Int) -> String {
        switch later {
        case 0: "Replaces this message and its reply."
        case 1: "Replaces this message and 1 later message, with their replies."
        default: "Replaces this message and \(later) later messages, with their replies."
        }
    }

    static func running(isReplying: Bool, tasks: Int, stopsSubagents: Bool = false) -> String? {
        let reply = isReplying
            ? "Sending stops the reply that is running\(stopsSubagents ? " and its subagents" : "")." : nil
        let background = tasks > 0 ? "Background tasks go on and report here." : nil
        let text = [reply, background].compactMap(\.self).joined(separator: " ")
        return text.isEmpty ? nil : text
    }
}
