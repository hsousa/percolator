import Foundation
import Testing
@testable import PercolatorProtocol

/// Remote images in a panel's detail (259, #1663, ADR 0071).
@Suite(.timeLimit(.minutes(1))) struct PanelImageWireTests {
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    private let tab = PanelTabID(host: HostID(rawValue: "h"), local: "t")

    private func json(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    @Test func theRequestsArePinned() throws {
        let image = Envelope.request(id: 1, .panelImage(PanelImageParams(sessionID: session, tabID: tab, url: "https://a.example/i.png")))
        #expect(try json(image) == #"{"id":1,"method":"panel.image","params":{"sessionID":"h:s","tabID":"h:t","url":"https://a.example/i.png"},"type":"req"}"#)
        #expect(try decode(Envelope.self, json(image)) == image)
        let allow = Envelope.request(id: 2, .panelSetImageHost(PanelImageHostParams(sessionID: session, tabID: tab, host: "a.example", allowed: true)))
        #expect(try json(allow)
            == #"{"id":2,"method":"panel.setImageHost","params":{"allowed":true,"host":"a.example","sessionID":"h:s","tabID":"h:t"},"type":"req"}"#)
        #expect(try decode(Envelope.self, json(allow)) == allow)
        for method in ["panel.image", "panel.setImageHost"] {
            #expect(!ProtocolFeature.isSupported(method: method, byPeer: 258) && ProtocolFeature.isSupported(method: method, byPeer: 259))
        }
    }

    /// A malformed project never reads as the host's own panel.
    @Test func aMalformedScopeFailsTheRequest() {
        #expect(throws: DecodingError.self) { try decode(PanelImageHostParams.self, #"{"panel":"p","projectID":7,"host":"a.example","allowed":true}"#) }
        #expect(throws: DecodingError.self) { try decode(PanelImageHostParams.self, #"{"panel":"p","host":"a.example"}"#) }
    }

    @Test func theAnswerIsPinnedAndTolerant() throws {
        let answer = Envelope.response(id: 3, .panelImage(PanelImage(state: .loaded, data: Data([1, 2, 3]))))
        #expect(try json(answer).contains(#""result":{"kind":"panelImage","value":{"data":"AQID","state":"loaded"}}"#))
        #expect(try decode(Envelope.self, json(answer)) == answer)
        #expect(try decode(PanelImage.self, #"{"state":"later","message":"m"}"#) == PanelImage(state: .failed, message: "m"))
        #expect(try decode(PanelImage.self, #"{"state":"loaded","data":7}"#) == PanelImage(state: .failed))
    }

    @Test func aMalformedListOfHostsReadsNil() throws {
        #expect(try decode(PanelView.self, #"{"sessionID":"h:s","tabID":"h:t","imageHosts":["a.example"]}"#).imageHosts == ["a.example"])
        #expect(try decode(PanelView.self, #"{"sessionID":"h:s","tabID":"h:t","imageHosts":7}"#).imageHosts == nil)
        #expect(try decode(PanelInfo.self, #"{"name":"n","folder":"/f","imageHosts":7}"#).imageHosts == nil)
    }

    @Test(arguments: [
        ("https://GitHub.com/a.png", "github.com"), ("https://a.example.:443/x?y=1", "a.example"), ("https://bücher.example/i.png", "xn--bcher-kva.example"),
        ("https://93.184.216.34/i.png", "93.184.216.34"),
    ])
    func anAddressIsAllowedByItsExactHost(_ address: String, _ host: String) throws {
        #expect(PanelImageAddress.host(of: try #require(URL(string: address))) == host)
        #expect(PanelImageAddress.isValid(host: host))
    }

    @Test(arguments: ["http://a.example/i.png", "https://u:p@a.example/i.png", "https://u@a.example/i.png", "https://a.example:8443/i.png", "ftp://a.example/i", "data:image/png;base64,AA", "/i.png"])
    func anAddressThatIsNeverFetchedHasNoHost(_ address: String) throws {
        #expect(PanelImageAddress.host(of: try #require(URL(string: address))) == nil)
    }

    @Test(arguments: ["", "A.example", "a.example.", "a b", "a/b", "a%2Fb", "a.example\u{202E}"])
    func aHostOutsideThatFormIsInvalid(_ host: String) {
        #expect(!PanelImageAddress.isValid(host: host))
    }

    @Test(arguments: [(600, 4000, 4000), (4096, 1024, 4096), (4096, 4096, 2048), (8000, 1200, 5287), (20_000, 20, 8192), (1, 1, 1)])
    func aPictureKeepsItsSizeUpToAPixelCount(_ width: Int, _ height: Int, _ edge: Int) {
        #expect(PanelImage.longEdge(width: width, height: height) == edge)
        #expect(PanelImage.longEdge(width: height, height: width) == edge)
    }
}
