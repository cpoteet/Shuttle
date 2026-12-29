import ShuttleUI
import Testing

@MainActor @Suite struct QuitQuestionTests {
    @Test func aQuitAsksAboutWhatItStops() {
        #expect(QuitQuestion(running: 0, scheduled: 0) == nil)
        #expect(QuitQuestion(running: 1, scheduled: 0)?.title == "1 task still running. Quit and stop it?")
        #expect(QuitQuestion(running: 2, scheduled: 0)?.detail == "")
        #expect(QuitQuestion(running: 2, scheduled: 1)?.detail == "1 scheduled task won’t run while Shuttle is closed.")
        #expect(QuitQuestion(running: 0, scheduled: 2)?.title
            == "2 scheduled tasks won’t run while Shuttle is closed. Quit anyway?")
    }
}
