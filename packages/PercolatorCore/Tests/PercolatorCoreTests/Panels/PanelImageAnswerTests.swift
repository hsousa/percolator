import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// What a panel may print for an `image` event (#1663), and `panel.json`'s `images`.
@Suite(.timeLimit(.minutes(1))) struct PanelImageAnswerTests {
    private func parse(_ json: String) throws -> PanelImageAnswer { try PanelImageAnswer(printed: Data(json.utf8), panelAPI: 1) }

    @Test func nothingToSayAnAddressOrHeaders() throws {
        #expect(try parse(#"{"panelAPI":1,"image":null}"#) == PanelImageAnswer())
        #expect(try parse(#"{"panelAPI":1,"image":{}}"#) == PanelImageAnswer())
        #expect(try parse(#"{"panelAPI":1,"image":{"url":"https://a.example/x.png","headers":{"X-Key":"v"}}}"#)
            == PanelImageAnswer(url: "https://a.example/x.png", headers: ["X-Key": "v"]))
    }

    @Test(arguments: [
        "", "[]", "{}", #"{"panelAPI":1}"#, #"{"panelAPI":2,"image":null}"#, #"{"panelAPI":1,"image":"x"}"#, #"{"panelAPI":1,"image":{"url":7}}"#,
        #"{"panelAPI":1,"image":{"url":"http://a.example/x.png"}}"#, #"{"panelAPI":1,"image":{"url":"file:///etc/passwd"}}"#,
        #"{"panelAPI":1,"image":{"headers":[]}}"#, #"{"panelAPI":1,"image":{"headers":{"X":1}}}"#, #"{"panelAPI":1,"image":{"headers":{"":"v"}}}"#,
        #"{"panelAPI":1,"image":{"headers":{"X Y":"v"}}}"#, #"{"panelAPI":1,"image":{"headers":{"X":"a\r\nHost: b"}}}"#,
        #"{"panelAPI":1,"image":{"headers":{"Host":"b"}}}"#, #"{"panelAPI":1,"image":{"headers":{"content-length":"1"}}}"#,
        #"{"panelAPI":1,"image":{"headers":{"Proxy-Authorization":"b"}}}"#, #"{"panelAPI":1,"image":{"headers":{"X":"a","x":"b"}}}"#,
    ])
    func anythingElseIsRefused(json: String) {
        #expect(throws: PanelImageAnswer.Invalid.self) { try parse(json) }
    }

    @Test func headersAreBoundedAndTheirValuesNeverQuoted() throws {
        let many = (0...PanelImageAnswer.maxHeaders).map { "\"X-\($0)\":\"v\"" }.joined(separator: ",")
        #expect(throws: PanelImageAnswer.Invalid.self) { try parse(#"{"panelAPI":1,"image":{"headers":{\#(many)}}}"#) }
        let long = String(repeating: "s", count: PanelImageAnswer.maxHeaderBytes)
        #expect(throws: PanelImageAnswer.Invalid.self) { try parse(#"{"panelAPI":1,"image":{"headers":{"X":"\#(long)"}}}"#) }
        let error = #expect(throws: PanelImageAnswer.Invalid.self) { try parse(#"{"panelAPI":1,"image":{"headers":{"X":"secret\n"}}}"#) }
        #expect(error?.message.contains("secret") == false)
    }

    @Test func theManifestSaysWhetherItAnswers() throws {
        func manifest(_ images: String) throws -> PanelManifest {
            try PanelManifest.parse(Data(#"{"panelAPI":1,"title":"T","run":"./run","capabilities":[]\#(images)}"#.utf8))
        }
        #expect(try !manifest("").images)
        #expect(try manifest(#","images":true"#).images)
        #expect(try !manifest(#","images":false"#).images)
        #expect(throws: PanelManifestError.self) { try manifest(#","images":"yes""#) }
    }
}
