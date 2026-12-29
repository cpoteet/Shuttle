import ShuttleCore
import SwiftUI

// See docs/notes/implementation-notes.md#commands-from-a-reply
/// What a code block's Run does. A class, since a new value would redraw every code block.
final class CommandRunner {
    struct Place: Equatable {
        let session: String
        let folder: URL
        let isInPanel: Bool
    }

    var place: Place?
    private let runs: CommandRuns
    private let details: PanelDetails

    init(runs: CommandRuns, details: PanelDetails) {
        self.runs = runs
        self.details = details
    }

    func latest(_ command: String) -> CommandRun? {
        place.flatMap { runs.latest(command, in: $0.folder, session: $0.session) }
    }

    func run(_ command: String) {
        guard let place else { return }
        show(runs.run(command, in: place.folder, session: place.session))
    }

    func show(_ run: CommandRun) {
        if place?.isInPanel == true { details.push(.command(run)) } else { details.show(.command(run)) }
    }
}

private struct RunsCommands: ViewModifier {
    let place: CommandRunner.Place
    @State private var runner: CommandRunner

    init(runs: CommandRuns, details: PanelDetails, place: CommandRunner.Place) {
        self.place = place
        let runner = CommandRunner(runs: runs, details: details)
        runner.place = place
        _runner = State(initialValue: runner)
    }

    func body(content: Content) -> some View {
        content
            .environment(\.commandRunner, runner)
            .onChange(of: place) { runner.place = place }
    }
}

extension View {
    /// Shell commands in the replies in `self` get a Run button.
    public func runsCommands(_ runs: CommandRuns, showingIn details: PanelDetails, session: String, folder: URL,
                             isInPanel: Bool = false) -> some View {
        modifier(RunsCommands(runs: runs, details: details,
                              place: .init(session: session, folder: folder, isInPanel: isInPanel)))
    }
}

extension EnvironmentValues {
    @Entry var commandRunner: CommandRunner?
}
