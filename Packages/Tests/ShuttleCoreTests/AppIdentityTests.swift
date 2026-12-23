import ShuttleCore
import Testing

struct AppIdentityTests {
    @Test func theInstalledAppIsShuttle() {
        #expect(AppIdentity(bundleIdentifier: "com.siolon.Shuttle").name == "Shuttle")
    }

    @Test(arguments: ["com.siolon.Shuttle.dev", "com.siolon.Shuttle.perfbase", "com.siolon.shuttle", "", nil])
    func everyOtherBuildIsShuttleDev(bundleIdentifier: String?) {
        #expect(AppIdentity(bundleIdentifier: bundleIdentifier).name == "Shuttle Dev")
    }
}
