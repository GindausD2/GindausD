import XCTest
@testable import MaxBrain

final class CodexReviewProtocolTests: XCTestCase {
    typealias Review = CodexReviewProtocol
    let path = "/Users/me/Max"
    func authorized(_ review: Review) -> Review.Object {
        ["activePermissionProfile": ["id": review.profile], "runtimeWorkspaceRoots": [path],
         "cwd": path, "approvalPolicy": "never", "sandbox": ["type": "readOnly", "networkAccess": false] as Review.Object,
         "thread": ["id": "t", "ephemeral": true] as Review.Object]
    }
    func testGatedStartScopedOutputAndStop() throws {
        var r = try Review(root: path)
        XCTAssertThrowsError(try r.start("Analyze"))
        XCTAssertEqual(try r.receive(#"{"id":1,"result":{"platformOs":"macos"}}"#), .ready)
        let params = try XCTUnwrap(r.open["params"] as? Review.Object)
        XCTAssertEqual(params["permissions"] as? String, r.profile)
        let config = try XCTUnwrap(params["config"] as? Review.Object)
        let profiles = try XCTUnwrap(config["permissions"] as? [String: Review.Object])
        XCTAssertEqual(profiles[r.profile]?["filesystem"] as? [String: String], [path: "read"])
        XCTAssertEqual(profiles[r.profile]?["network"] as? [String: Bool], ["enabled": false])
        XCTAssertEqual(try r.receive(Review.json(["id": 2, "result": authorized(r)])), .opened)
        let start = try XCTUnwrap(try r.start("Analyze")["params"] as? Review.Object)
        XCTAssertEqual(start["permissions"] as? String, r.profile)
        XCTAssertEqual(try r.receive(#"{"id":3,"result":{"turn":{"id":"v"}}}"#), .started)
        let frame = #"{"method":"item/agentMessage/delta","params":{"threadId":"t","turnId":"v","delta":"ok"}}"#
        XCTAssertEqual(try r.receive(frame), .text("ok"))
        XCTAssertEqual(try r.receive(frame.replacingOccurrences(of: "\"v\"", with: "\"other\"")), .ignore)
        XCTAssertEqual(r.interrupt?["params"] as? [String: String], ["threadId": "t", "turnId": "v"])
        XCTAssertEqual(try r.receive(#"{"method":"turn/completed","params":{"threadId":"t","turn":{"id":"v","status":"interrupted"}}}"#), .completed("interrupted"))
    }
    func testRefusesUnknownExtraRootsAndPermissionRequests() throws {
        for path in ["/", "/Users/me", "/Users/me/..", "/Users/me/*", "/Users/me//x", "relative"] {
            XCTAssertThrowsError(try Review(root: path))
        }
        XCTAssertFalse(Review.validCredential(String(repeating: "x", count: 40) + "\n"))
        var r = try Review(root: path)
        _ = try r.receive(#"{"id":1,"result":{"platformOs":"macos"}}"#)
        for key in ["sandbox", "runtimeWorkspaceRoots", "activePermissionProfile", "approvalPolicy", "thread", "cwd"] {
            var result = authorized(r)
            result.removeValue(forKey: key)
            XCTAssertThrowsError(try r.receive(Review.json(["id": 2, "result": result])))
            XCTAssertThrowsError(try r.start("Review"))
        }
        var result = authorized(r)
        result["runtimeWorkspaceRoots"] = [path, "/"]
        XCTAssertThrowsError(try r.receive(Review.json(["id": 2, "result": result])))
        guard case let .deny(response) = try r.receive(#"{"id":7,"method":"item/permissions/requestApproval"}"#) else {
            return XCTFail("Approval request did not fail closed")
        }
        XCTAssertTrue(response.contains("error"))
        XCTAssertFalse(response.contains("result"))
    }
}
