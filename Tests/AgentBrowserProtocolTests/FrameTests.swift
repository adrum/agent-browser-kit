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

    @Test func helloSaysWhichAppItIs() throws {
        let me = BrowserIdentity(name: "Mac", device: "mac", app: "acme-browser", viewport: Viewport(width: 800, height: 600))
        let text = try FrameCoder.encode(.hello(me))
        #expect(text.contains(#""app":"acme-browser""#))
        #expect(try FrameCoder.decode(text).identity?.app == "acme-browser")
        #expect(BrowserSummary(id: "br-1", identity: me).app == "acme-browser")
    }

    @Test func helloSaysItHostsHeadlessBrowsers() throws {
        let host = BrowserIdentity(name: "Mac", device: "mac", hostsHeadless: true, viewport: Viewport(width: 800, height: 600))
        let text = try FrameCoder.encode(.hello(host))
        #expect(text.contains(#""hostsHeadless":true"#))
        #expect(try FrameCoder.decode(text).identity?.hostsHeadless == true)
        let plain = BrowserIdentity(name: "Phone", device: "iphone", viewport: Viewport(width: 393, height: 852))
        #expect(!(try FrameCoder.encode(.hello(plain))).contains("hostsHeadless"))
        // An identity saved before the field existed still decodes.
        let old = try JSONDecoder().decode(BrowserIdentity.self, from: Data(#"{"name":"Old","device":"mac","remote":false,"headless":false,"tabs":false,"viewport":{"width":1,"height":1}}"#.utf8))
        #expect(!old.hostsHeadless)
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

    @Test func resourceTimingLoadsKeepTheirTimesAndSizes() throws {
        let json = #"{"id":"r3","url":"https://a.test/app.css","type":"link","size":0,"startedAt":1764420000100.5,"responseStart":1764420000120,"responseEnd":1764420000130,"encoded":2048,"decoded":8192,"contentType":"text/css","protocol":"h2"}"#
        let r = try JSONDecoder().decode(NetworkRequest.self, from: Data(json.utf8))
        #expect(r.startedAt == 1764420000100.5)
        #expect(r.responseEnd == 1764420000130)
        #expect(r.decoded == 8192)
        #expect(r.contentType == "text/css")
        #expect(r.protocol == "h2")
        #expect(r.summary.protocol == "h2")
    }

    @Test func jsonValueRoundTrips() throws {
        let v: JSONValue = .object(["a": .array([.number(1), .number(1.5), .bool(true), .null, .string("s")])])
        let back = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(v))
        #expect(back == v)
    }

    @Test func foundationNumbersStayNumbers() {
        #expect(JSONValue(any: NSNumber(value: 0)) == .number(0))
        #expect(JSONValue(any: NSNumber(value: 1)) == .number(1))
        #expect(JSONValue(any: NSNumber(value: 2.5)) == .number(2.5))
        #expect(JSONValue(any: NSNumber(value: true)) == .bool(true))
        #expect(JSONValue(any: false) == .bool(false))
        #expect(JSONValue(any: ["cls": NSNumber(value: 0), "ok": true] as [String: Any])
                == .object(["cls": .number(0), "ok": .bool(true)]))
        let parsed = try! JSONSerialization.jsonObject(with: Data(#"{"a":0,"b":1,"c":true}"#.utf8))
        #expect(JSONValue(any: parsed) == .object(["a": .number(0), "b": .number(1), "c": .bool(true)]))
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
