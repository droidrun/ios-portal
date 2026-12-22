@testable import Autopilot
import XCTest

final class SignalingTests: XCTestCase {
    func testBodyDescribesTheSession() {
        let body = Json.parse(Json.string(Signaling.body(offerSdp: "v=0\r\nsdp", effort: "medium", draws: false)))!
        let session = body.obj("session")!
        let computer = session.obj("computer")!
        XCTAssertEqual(session.str("type"), "skydive")
        XCTAssertEqual(computer.str("platform"), "macos")
        XCTAssertEqual(computer.str("reasoning_effort"), "medium")
        XCTAssertEqual(computer.arr("command_extensions") as? [String], ["hangup"])
        XCTAssertEqual((computer.obj("drawing")?.arr("supported"))?.count, 0)
        let drawing = Signaling.body(offerSdp: "v=0", effort: "low", draws: true).obj("session")?.obj("computer")?.obj("drawing")
        XCTAssertEqual(drawing?["supported"] as? [String], ["ink"])
        XCTAssertEqual(computer.obj("timing")?["client_action_freshness"] as? Bool, true)
        XCTAssertEqual(body.obj("transport")?.num("dcid"), 0)
        XCTAssertEqual(body.obj("transport")?.str("sdp"), "v=0\r\nsdp")
    }

    func testAccessDeniedOnlyForEntitlementAnswers() {
        XCTAssertTrue(Signaling.refusal(403, "").accessDenied)
        XCTAssertTrue(Signaling.refusal(400, "skydive_not_enabled").accessDenied)
        XCTAssertTrue(Signaling.refusal(400, "Your account does not have access").accessDenied)
        XCTAssertTrue(Signaling.refusal(400, "You don\u{2019}t have access to Skydive").accessDenied)
        XCTAssertTrue(Signaling.refusal(400, "No access, see previous notice").accessDenied)
        XCTAssertFalse(Signaling.refusal(401, "").accessDenied)
        XCTAssertTrue(Signaling.refusal(401, "").unauthorized)
        XCTAssertFalse(Signaling.refusal(429, "").accessDenied)
        XCTAssertFalse(Signaling.refusal(400, "invalid access token").accessDenied)
        XCTAssertFalse(Signaling.refusal(400, "unsupported platform").accessDenied)
        XCTAssertFalse(Signaling.refusal(400, "<html>access denied</html>").accessDenied)
    }

    func testAnswerIsValidated() {
        let ok = #"{"session":{"id":"sess_1"},"transport":{"type":"webrtc","sdp":"v=0\r\n","dcid":0}}"#
        XCTAssertEqual(try Signaling.parseAnswer(ok).sessionId, "sess_1")
        for bad in [
            #"{"session":{"id":""},"transport":{"type":"webrtc","sdp":"v=0"}}"#,
            #"{"session":{"id":"x"},"transport":{"type":"ws","sdp":"v=0"}}"#,
            #"{"session":{"id":"x"},"transport":{"type":"webrtc","sdp":"nope"}}"#,
            #"{"session":{"id":"x"},"transport":{"type":"webrtc","sdp":"v=0","dcid":3}}"#,
            "not json",
        ] {
            XCTAssertThrowsError(try Signaling.parseAnswer(bad)) { XCTAssertTrue($0 is Signaling.Refused) }
        }
    }
}
