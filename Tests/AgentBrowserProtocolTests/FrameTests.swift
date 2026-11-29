import Foundation
import Testing
@testable import AgentBrowserProtocol

@Suite struct FrameTests {
    @Test func helloCarriesTheIdentity() throws {
        let me = BrowserIdentity(name: "Phone", device: "iphone", platform: "iOS 18", remote: true,
                                 viewport: Viewport(width: 393, height: 852))
        let back = try FrameCoder.decode(try FrameCoder.encode(.hello(me)))
        #expect(back.type == "hello")
        #expect(back.protocolVersion == AgentBrowserProtocolVersion.current)
        #expect(back.identity == me)
    }

    @Test func callIDsAreNumbersOrStrings() throws {
        let call = try FrameCoder.decode(#"{"type":"call","id":7,"method":"navigate","params":{"url":"https://a.test/"}}"#)
        #expect(call.id == .int(7))
        #expect(call.params == .object(["url": .string("https://a.test/")]))
        let welcome = try FrameCoder.decode(#"{"type":"welcome","id":"br-1"}"#)
        #expect(welcome.id == .string("br-1"))
    }

    @Test func omitsUnsetFields() throws {
        let text = try FrameCoder.encode(.console(level: "warn", text: "careful"))
        let obj = try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
        #expect(Set(obj.keys) == ["type", "level", "text"])
    }

    @Test func summariesDropBodiesAndHeaders() {
        let r = NetworkRequest(id: "1", url: "https://a.test/", status: 200, requestHeaders: ["a": "b"], responseBody: "x")
        #expect(r.summary.responseBody == nil)
        #expect(r.summary.requestHeaders == nil)
        #expect(r.summary.status == 200)
    }

    @Test func jsonValueRoundTrips() throws {
        let v: JSONValue = .object(["a": .array([.number(1), .number(1.5), .bool(true), .null, .string("s")])])
        let back = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(v))
        #expect(back == v)
    }

    @Test func everyMethodHasAWireName() {
        #expect(BrowserMethod(rawValue: "page_info") == .pageInfo)
        #expect(Set(BrowserMethod.allCases.map(\.rawValue)).count == BrowserMethod.allCases.count)
    }
}

@Suite struct DevicePresetTests {
    @Test func resolvesNamesAndReset() {
        #expect(DevicePreset.named("iphone")?.width == 393)
        #expect(DevicePreset.named("")?.id == "desktop")
        #expect(DevicePreset.named("reset")?.userAgent == nil)
        #expect(DevicePreset.named("toaster") == nil)
    }
}
