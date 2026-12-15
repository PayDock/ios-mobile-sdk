//
//  Standalone3DSPageScriptFailedTests.swift
//  MobileSDK
//
//  Copyright © 2026 Paydock Ltd.

import JavaScriptCore
import XCTest
@testable import MobileSDK
import PaydockTelemetry

@MainActor
final class Standalone3DSPageScriptFailedTests: XCTestCase {

    private typealias Posted = (handler: String, body: Any)

    private let telemetry = RecordingTelemetry()
    private var results: [Result<Standalone3DSResult, Standalone3DSError>] = []

    override func setUp() {
        super.setUp()
        MobileSDK.shared.configureMobileSDK(config: .init(environment: .sandbox))
        telemetry.bindAsCurrent()
        results = []
    }

    override func tearDown() {
        RecordingTelemetry.unbind()
        super.tearDown()
    }

    private func coordinatorWithAttempt() -> Standalone3DSWidget.Coordinator {
        let coordinator = Standalone3DSWidget.Coordinator(completion: { [unowned self] in self.results.append($0) },
                                                          isAppInBackground: { false })
        coordinator.payment = SdkTelemetry.startPayment(.standalone3ds)
        coordinator.steps = SdkTelemetry.startSteps(coordinator.payment)
        coordinator.notifyLoadingStart()
        return coordinator
    }

    private func postedByThePage(canvas3ds: String, file: StaticString = #filePath, line: UInt = #line) throws -> [Posted] {
        let context = try XCTUnwrap(JSContext())
        var posted: [Posted] = []
        let post: @convention(block) (String, JSValue) -> Void = { posted.append(($0, $1.toObject() as Any)) }
        context.exceptionHandler = { _, _ in XCTFail("the page script threw", file: file, line: line) }
        context.setObject(post, forKeyedSubscript: "nativePost" as NSString)
        context.evaluateScript("""
            var window = this;
            var handler = function (name) { return { postMessage: function (body) { nativePost(name, body); } }; };
            window.webkit = { messageHandlers: {
                PayDockMobileSDK: handler("PayDockMobileSDK"),
                \(Standalone3DSStepBridge.handlerName): handler("\(Standalone3DSStepBridge.handlerName)")
            } };
            window.addEventListener = function () {};
            var crypto = { randomUUID: function () { return "\(UUID().uuidString)"; } };
            var performance = { now: function () { return 1; } };
            var document = {
                createElement: function () { return {}; },
                getElementsByTagName: function () { return [{ appendChild: function () {} }]; }
            };
            window.paydock = { Canvas3ds: \(canvas3ds) };
            """)
        let html = Standalone3DSWidget.html("token")
        let scripts = try NSRegularExpression(pattern: "<script[^>]*>(.*?)</script>", options: .dotMatchesLineSeparators)
        for match in scripts.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            context.evaluateScript(String(html[try XCTUnwrap(Range(match.range(at: 1), in: html))]))
        }
        return posted
    }

    private static func canvas3ds(load: String = "") -> String {
        "function () { this.setEnv = function () {}; this.on = function () {}; this.load = function () { \(load) }; }"
    }

    func testPageScriptFailed_FailsTheWidget() {
        let coordinator = coordinatorWithAttempt()

        coordinator.handleMessage(["event": "pageScriptFailed"])

        XCTAssertEqual(results.count, 1)
        guard case .failure(let failure)? = results.first, case .webViewFailed(let error) = failure else {
            return XCTFail("not a webViewFailed failure")
        }
        XCTAssertEqual(failure.code, "STANDALONE_3DS_WEBVIEW_FAILED")
        XCTAssertEqual(error.domain, Standalone3DSError.errorDomain)
        XCTAssertEqual(error.code, 2)
        XCTAssertEqual(Standalone3DSError.ErrorCode.pageScriptFailed.rawValue, 2)
        XCTAssertFalse(coordinator.isLoading)
        XCTAssertTrue(coordinator.hasEnded)
        XCTAssertNil(coordinator.payment)
        XCTAssertEqual(telemetry.payments, [
            .started(.standalone3ds), .finished(.standalone3ds, .error, "STANDALONE_3DS_WEBVIEW_FAILED")
        ])
        XCTAssertEqual(telemetry.steps.map(\.name), [.widgetFailed])
        XCTAssertEqual(telemetry.steps.last?.fields.terminalIndex, 1)
    }

    func testSecondPageScriptFailed_DeliversNothingMore() {
        let coordinator = coordinatorWithAttempt()

        coordinator.handleMessage(["event": "pageScriptFailed"])
        coordinator.handleMessage(["event": "pageScriptFailed"])

        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(telemetry.payments.count, 2)
        XCTAssertEqual(telemetry.steps.map(\.name), [.widgetFailed])
    }

    func testPageScriptFailedAfterAFinalResult_StillDeliversAFailure() {
        let coordinator = coordinatorWithAttempt()

        coordinator.handleMessage(["event": "chargeAuthSuccess", "charge3dsId": "id_1"])
        coordinator.handleMessage(["event": "pageScriptFailed"])

        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(try? results.first?.get().event, .chargeAuthSuccess)
        XCTAssertEqual(telemetry.payments, [.started(.standalone3ds), .finished(.standalone3ds, .success, nil)])
        XCTAssertEqual(telemetry.steps.map(\.name), [.authSuccess, .widgetFailed])
        XCTAssertEqual(telemetry.steps.map(\.fields.terminalIndex), [1, 2])
    }

    func testThrowingPageScript_PostsLoadFailedAndPageScriptFailed() throws {
        let stubs = [
            (canvas3ds: "function () { throw new TypeError('zzyzx'); }", errorName: "TypeError"),
            (canvas3ds: Self.canvas3ds(load: "throw new RangeError('zzyzx');"), errorName: "RangeError")
        ]

        for stub in stubs {
            let posted = try postedByThePage(canvas3ds: stub.canvas3ds)
            let events = posted.filter { $0.handler == "PayDockMobileSDK" }.compactMap { $0.body as? [String: String] }
            let steps = posted.filter { $0.handler == Standalone3DSStepBridge.handlerName }.compactMap { $0.body as? [String: Any] }
            let failed = steps.filter { $0["step"] as? String == "load_failed" }

            XCTAssertEqual(events, [["event": "pageScriptFailed"]], stub.errorName)
            XCTAssertEqual(failed.map { $0["errorName"] as? String }, [stub.errorName])
            XCTAssertFalse(steps.contains { $0["step"] as? String == "load_called" }, stub.errorName)
            XCTAssertEqual(posted.count, events.count + steps.count)
            XCTAssertFalse(String(describing: posted).contains("zzyzx"))
        }
    }

    func testThrowingPageScript_GivesLoadFailedThenWidgetFailed() throws {
        let coordinator = coordinatorWithAttempt()
        let bridge = Standalone3DSStepBridge(coordinator)

        for message in try postedByThePage(canvas3ds: "function () { throw new TypeError('zzyzx'); }") {
            if message.handler == "PayDockMobileSDK" {
                coordinator.handleMessage(message.body)
            } else {
                bridge.handle(message.body)
            }
        }

        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(telemetry.steps.map(\.name), [.pageHtmlLoaded, .loadFailed, .widgetFailed, .clientSdkLoaded])
        XCTAssertEqual(telemetry.steps.map(\.fields.errorName), [nil, "TypeError", nil, nil])
    }

    func testPageScriptThatDoesNotThrow_PostsNoPageScriptFailed() throws {
        let posted = try postedByThePage(canvas3ds: Self.canvas3ds())

        XCTAssertEqual(posted.map(\.handler), Array(repeating: Standalone3DSStepBridge.handlerName, count: 3))
        XCTAssertEqual(posted.compactMap { ($0.body as? [String: Any])?["step"] as? String },
                       ["page_html_loaded", "client_sdk_loaded", "load_called"])
    }
}
