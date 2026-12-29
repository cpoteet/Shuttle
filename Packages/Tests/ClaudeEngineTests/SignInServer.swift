import Foundation

/// `scripts/cli/sign_in_server.py`, and a browser that approves or refuses at once.
final class SignInServer {
    let address: String
    private let process = Process()

    init(script: String) throws {
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", script]
        process.standardOutput = output
        try process.run()
        address = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    deinit { process.terminate() }

    @Sendable static func approve(_ page: URL) async throws { _ = try await URLSession.shared.data(from: page) }

    @Sendable static func refuse(_ page: URL) async throws {
        let query = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let back = query.first(where: { $0.name == "redirect_uri" })?.value,
              var answer = URLComponents(string: back) else { throw URLError(.badURL) }
        answer.queryItems = [URLQueryItem(name: "error", value: "access_denied")] + query.filter { $0.name == "state" }
        guard let url = answer.url else { throw URLError(.badURL) }
        _ = try await URLSession.shared.data(from: url)
    }
}
