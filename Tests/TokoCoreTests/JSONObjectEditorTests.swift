import Foundation
import Testing
@testable import TokoCore

final class JSONObjectEditorTests {
    private func editor(_ text: String) throws -> JSONObjectEditor { try JSONObjectEditor(Data(text.utf8)) }
    private func text(_ editor: JSONObjectEditor) -> String { String(decoding: editor.data, as: UTF8.self) }

    @Test func addingThenRemovingGivesBackTheSameBytes() throws {
        let samples = [
            "{}",
            "{\"a\":1}",
            "{\n  \"b\": [1, {\"statusLine\": 2}],\n  \"a\": \"x, } \\\" 中文\"\n}\n",
            "{\r\n\t\"z\" : null ,\r\n\t\"a\" : { \"n\" : [ ] }\r\n}\r\n",
        ]
        for sample in samples {
            var editor = try editor(sample)
            try editor.set("statusLine", raw: "{\"x\":[1,2]}")
            #expect(try editor.rawValue("statusLine") == "{\"x\":[1,2]}")
            #expect(try (JSONSerialization.jsonObject(with: editor.data) as? [String: Any]) != nil)
            try editor.remove("statusLine")
            #expect(text(editor) == sample)
        }
    }

    @Test func replacingLeavesTheRestAlone() throws {
        var editor = try editor("{ \"z\": 1,\n \"statusLine\": {\"a\": \"}\"} , \"b\": 2 }")
        try editor.set("statusLine", raw: "3")
        #expect(text(editor) == "{ \"z\": 1,\n \"statusLine\": 3 , \"b\": 2 }")
    }

    @Test func removingTheFirstOfSeveral() throws {
        var editor = try editor("{\n  \"statusLine\": 1,\n  \"b\": 2\n}")
        try editor.remove("statusLine")
        #expect(text(editor) == "{\n  \"b\": 2\n}")
    }

    @Test func findsAnEscapedKey() throws {
        #expect(try editor("{\"status\\u004cine\": 7}").rawValue("statusLine") == "7")
    }

    @Test func rejectsWhatItCannotEditSafely() throws {
        for bad in ["", "[]", "{", "{\"a\":1,}extra", "// note\n{}"] {
            #expect(throws: (any Error).self, Comment(rawValue: bad)) { try editor(bad) }
        }
    }
}
