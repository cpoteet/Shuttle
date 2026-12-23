import Foundation
import Testing
@testable import ShuttleCore

/// See docs/notes/implementation-notes.md#tool-server-questions
@Suite struct ServerQuestionTests {
    private static let schema: JSONValue = ["type": "object", "required": ["name"], "properties": [
        "name": ["type": "string"], "daily": ["type": "boolean", "default": false],
        "color": ["type": "string", "enum": ["r", "b"], "enumNames": ["Red", "Blue"], "default": "b"],
        "days": ["type": "integer"],
    ]]

    private static func question(mode: String? = "form", schema: JSONValue? = nil, order: [String] = [],
                                 link: String? = nil) -> ServerQuestion? {
        ServerQuestion(message: "Set up", server: "mail", mode: mode, schema: schema, order: order, link: link)
    }

    private static func fields(_ question: ServerQuestion?) -> [AgentQuestion] {
        if case .questions(let questions) = question?.card { questions } else { [] }
    }

    @Test func aFormShowsEveryFieldAndSaysWhichAreOptional() {
        let fields = Self.fields(Self.question(schema: Self.schema))
        #expect(fields.map(\.header) == ["name", "color", "daily", "days"])
        #expect(fields.map(\.isOptional) == [false, true, true, true])
        #expect(fields.map(\.allowsOther) == [true, false, false, true])
        #expect(fields[1].question == "Asked by the mail tool server\nSet up\ncolor\nSuggested: Blue")
        #expect(fields[2].question.hasSuffix("daily\nSuggested: No"))
        #expect(Self.fields(Self.question(schema: Self.schema, order: ["days", "gone", "name"])).map(\.header)
            == ["days", "name", "color", "daily"])
    }

    @Test func fieldsWithoutAnAnswerAreLeftOut() throws {
        let question = try #require(Self.question(schema: Self.schema))
        let fields = Self.fields(question)
        #expect(question.answer(.answer([fields[0].question: ["Ann"], fields[1].question: ["Red"],
                                         fields[3].question: ["3"]]))
            == ["action": "accept", "content": ["name": "Ann", "color": "r", "days": 3]])
        #expect(question.answer(.deny(message: nil, interrupt: true)) == ["action": "decline"])
        for typed in ["nan", "1e999", "three"] {
            #expect(question.answer(.answer([fields[3].question: [typed]]))["content"] == ["days": .string(typed)])
        }
    }

    @Test func choicesThatReadTheSameStayApart() throws {
        let question = try #require(Self.question(schema: ["properties": ["to": ["type": "string", "oneOf": [
            ["const": "a1", "title": "Ann"], ["const": "a2", "title": "Ann"], ["const": "b", "title": "Bo"],
        ]]]]))
        let field = try #require(Self.fields(question).first)
        #expect(field.options.map(\.label) == ["Ann (a1)", "Ann (a2)", "Bo"])
        #expect(question.answer(.answer([field.question: ["Ann (a2)"]]))["content"] == ["to": "a2"])
    }

    /// An app request has no fields at all; one with only optional ones is still a form.
    @Test func onlyAFormWithoutFieldsIsAYesOrNo() {
        #expect(Self.question(schema: ["type": "object", "properties": [:]])?.isApproval == true)
        #expect(Self.question(mode: nil)?.answer(.allow) == ["action": "accept", "content": [:]])
        #expect(Self.question(schema: ["properties": ["note": ["type": "string"]]])?.isForm == true)
    }

    @Test(arguments: [("https://example.com/in?a=b", true), ("HTTP://example.com", true), ("file:///etc/passwd", false),
                      ("shortcuts://run", false), ("javascript:alert(1)", false), ("https://", false)])
    func onlyAWebAddressOpens(address: String, opens: Bool) throws {
        let question = try #require(Self.question(mode: "url", link: address))
        #expect((question.link != nil) == opens)
        guard case .tool(_, let shown, _, nil, nil) = question.card else {
            Issue.record("no card")
            return
        }
        #expect(shown == question.link?.absoluteString ?? address)
        #expect(question.answer(.allow) == ["action": "accept"])
    }

    @Test func whatCannotBeShownIsNoQuestion() {
        #expect(Self.question(mode: "openai/userVerification") == nil)
        #expect(Self.question(mode: "url") == nil)
        #expect(ServerQuestion(message: "", server: nil, mode: "form", schema: nil, link: nil) == nil)
    }
}
