import Foundation

// See docs/notes/implementation-notes.md#the-brake
struct FamilyBrake {
    static let mostTurns = 10
    static let window: TimeInterval = 600

    private var turns: [Date] = []

    /// Another session began a turn; true when that is one too many since the user last wrote.
    mutating func turnBegan(at date: Date) -> Bool {
        turns.removeAll { date.timeIntervalSince($0) > Self.window }
        turns.append(date)
        return turns.count > Self.mostTurns
    }
}

extension Workspace {
    /// Whether Shuttle holds the family's reports and messages until the user writes or continues it.
    public func isFamilyPaused(_ ref: SessionRef) -> Bool { pausedFamilies.contains(familyTop(of: ref).sessionID) }

    /// The user lets a paused family go on.
    public func continueFamily(of ref: SessionRef) { releaseBrake(of: ref) }

    /// `controller`'s session starts the turn another session's words began.
    func brakeTurnBegan(in controller: SessionController, of ref: SessionRef) {
        let top = familyTop(of: ref)
        if pausedFamilies.contains(top.sessionID) {
            familyWork.stoppedByBrake.insert(ref.sessionID)
            Task { await controller.interrupt() }
        } else if familyWork.brakes[top.sessionID, default: FamilyBrake()].turnBegan(at: now()) {
            pause(top)
        }
    }

    func releaseBrake(of ref: SessionRef) {
        let top = familyTop(of: ref)
        familyWork.brakes[top.sessionID] = nil
        familyWork.pauseLines[top.sessionID] = nil
        guard pausedFamilies.remove(top.sessionID) != nil else { return }
        deliverReports(to: top)
    }

    private func pause(_ top: SessionRef) {
        pausedFamilies.insert(top.sessionID)
        familyWork.pauseLines[top.sessionID] = SessionLine(
            id: "paused-" + UUID().uuidString.lowercased(), kind: .paused, name: title(of: top),
            text: "These sessions began more than \(FamilyBrake.mostTurns) turns in each other within "
                + "\(Int(FamilyBrake.window / 60)) minutes, without a word from you. Reports wait, and a message "
                + "between them is stopped, until you continue or write in one of them.", at: now())
        if let controller = hostedController(for: top) { showPause(of: top, in: controller) }
        postHeldNotices(ofReportsTo: top)
    }

    /// The agent's history doesn't have the line, so each controller of the parent gets it anew.
    func showPause(of ref: SessionRef, in controller: SessionController) {
        guard let line = familyWork.pauseLines[ref.sessionID], hosts(controller, as: ref) else { return }
        let item = ThreadItem.session(line)
        guard !controller.model.items.contains(where: { $0.id == item.id }) else { return }
        controller.receive(.sessionLine(line))
    }
}
