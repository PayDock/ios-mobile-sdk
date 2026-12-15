//
//  Standalone3DSStepBridgeTests.swift
//  MobileSDK
//
//  Copyright © 2026 Paydock Ltd.

import JavaScriptCore
import XCTest
@testable import MobileSDK
import PaydockTelemetry

@MainActor
final class Standalone3DSStepBridgeTests: XCTestCase {

    private final class Loading: WidgetLoadingDelegate {
        var calls = 0
        func loadingDidStart() { calls += 1 }
        func loadingDidFinish() { calls += 1 }
    }

    private let telemetry = RecordingTelemetry()
    private let loading = Loading()
    private let pageId = UUID().uuidString.lowercased()
    private var delivered = 0
    private var progress = 0

    override func setUp() {
        super.setUp()
        MobileSDK.shared.configureMobileSDK(config: .init(environment: .sandbox))
        telemetry.bindAsCurrent()
    }

    override func tearDown() {
        RecordingTelemetry.unbind()
        super.tearDown()
    }

    private func coordinator(withTrail: Bool = true) -> Standalone3DSWidget.Coordinator {
        let coordinator = Standalone3DSWidget.Coordinator(completion: { [weak self] _ in self?.delivered += 1 },
                                                          loadingDelegate: loading,
                                                          onProgress: { [weak self] _ in self?.progress += 1 },
                                                          isAppInBackground: { false })
        coordinator.payment = SdkTelemetry.startPayment(.standalone3ds)
        if withTrail {
            coordinator.steps = SdkTelemetry.startSteps(coordinator.payment)
        }
        return coordinator
    }

    private func message(_ step: String, _ fields: [String: Any] = [:]) -> [String: Any] {
        fields.merging(["step": step, "pageId": pageId]) { _, new in new }
    }

    private func postedByThePage(afterTheFirstBlock middle: String = "", afterTheSecondBlock last: String = "",
                                 handler: String = Standalone3DSStepBridge.handlerName,
                                 file: StaticString = #filePath, line: UInt = #line) throws -> [Any] {
        let context = try XCTUnwrap(JSContext())
        var posted: [Any] = []
        let post: @convention(block) (JSValue) -> Void = { posted.append($0.toObject() as Any) }
        context.exceptionHandler = { _, _ in XCTFail("the page script threw", file: file, line: line) }
        context.setObject(post, forKeyedSubscript: "nativePost" as NSString)
        let blocks = [Standalone3DSStepBridge.pageStartScript, Standalone3DSStepBridge.clientSdkScript].map {
            $0.replacingOccurrences(of: "<script>", with: "").replacingOccurrences(of: "</script>", with: "")
        }
        context.evaluateScript("""
            var window = this;
            var listeners = [];
            window.webkit = { messageHandlers: { \(handler): { postMessage: nativePost } } };
            window.addEventListener = function (name, listener) { if (name === "error") { listeners.push(listener); } };
            var crypto = { randomUUID: function () { return "\(pageId)"; } };
            var clock = [7.25, 327.6];
            var performance = { now: function () { return clock.length > 1 ? clock.shift() : clock[0]; } };
            """)
        context.evaluateScript(blocks[0])
        context.evaluateScript(middle)
        context.evaluateScript(blocks[1])
        context.evaluateScript(last)
        return posted
    }

    func testThePageScripts_PostWhatTheBridgeReads() throws {
        let coordinator = coordinator()
        let bridge = Standalone3DSStepBridge(coordinator)

        try postedByThePage(afterTheFirstBlock: "window.paydock = { version: 'v1.150.2' };").forEach(bridge.handle)

        XCTAssertEqual(telemetry.steps, [
            .init(name: .pageHtmlLoaded, seq: 1, fields: .init(pageId: pageId)),
            .init(name: .clientSdkLoaded, seq: 2, fields: .init(durationMs: 320, pageId: pageId, clientSdkVersion: "v1.150.2")),
            .init(name: .loadCalled, seq: 3, fields: .init(pageId: pageId))
        ])
    }

    func testThePageScripts_AfterAScriptError_PostLoadFailedOnce_AndNoLoadCalled() throws {
        let coordinator = coordinator()
        let bridge = Standalone3DSStepBridge(coordinator)
        let scriptError = """
            window.paydock = {};
            listeners[0]({ error: new TypeError("zzyzx") });
            listeners[0]({ error: new RangeError("zzyzx") });
            """

        try postedByThePage(afterTheFirstBlock: scriptError).forEach(bridge.handle)

        XCTAssertEqual(telemetry.steps, [
            .init(name: .pageHtmlLoaded, seq: 1, fields: .init(pageId: pageId)),
            .init(name: .loadFailed, seq: 2, fields: .init(errorName: "TypeError", pageId: pageId)),
            .init(name: .clientSdkLoaded, seq: 3, fields: .init(durationMs: 320, pageId: pageId))
        ])
        XCTAssertFalse(String(describing: telemetry.events).contains("zzyzx"))
    }

    func testThePageScripts_WithoutTheClientSdk_PostOnlyThePageStart() throws {
        let coordinator = coordinator()
        let bridge = Standalone3DSStepBridge(coordinator)

        try postedByThePage().forEach(bridge.handle)

        XCTAssertEqual(telemetry.steps.map(\.name), [.pageHtmlLoaded])
    }

    func testThePageScripts_WithoutTheirHandler_PostNothingAndDoNotThrow() throws {
        XCTAssertTrue(try postedByThePage(afterTheFirstBlock: "window.paydock = {};", handler: "PayDockMobileSDK").isEmpty)
    }

    func testEachPageStep_MapsToItsStep_WithThePageId() {
        let coordinator = coordinator()
        let bridge = Standalone3DSStepBridge(coordinator)

        bridge.handle(message("page_html_loaded"))
        bridge.handle(message("client_sdk_loaded", ["version": "v1.150.2", "durationMs": 320]))
        bridge.handle(message("load_called"))
        bridge.handle(message("load_failed", ["errorName": "TypeError"]))

        XCTAssertEqual(telemetry.steps, [
            .init(name: .pageHtmlLoaded, seq: 1, fields: .init(pageId: pageId)),
            .init(name: .clientSdkLoaded, seq: 2, fields: .init(durationMs: 320, pageId: pageId, clientSdkVersion: "v1.150.2")),
            .init(name: .loadCalled, seq: 3, fields: .init(pageId: pageId)),
            .init(name: .loadFailed, seq: 4, fields: .init(errorName: "TypeError", pageId: pageId))
        ])
    }

    func testFieldsOfAnotherStep_AreLeftOut() {
        let coordinator = coordinator()
        let bridge = Standalone3DSStepBridge(coordinator)
        let fields: [String: Any] = ["version": "v1.150.2", "durationMs": 320, "errorName": "TypeError", "extra": "zzyzx"]

        bridge.handle(message("page_html_loaded", fields))
        bridge.handle(message("load_called", fields))
        bridge.handle(message("client_sdk_loaded"))

        XCTAssertEqual(telemetry.steps.map(\.fields), [.init(pageId: pageId), .init(pageId: pageId), .init(pageId: pageId)])
        XCTAssertFalse(String(describing: telemetry.events).contains("zzyzx"))
    }

    func testMalformedMessages_AreDropped_AndTouchNothing() {
        let coordinator = coordinator()
        let bridge = Standalone3DSStepBridge(coordinator)
        let bodies: [Any] = [
            "page_html_loaded", ["page_html_loaded"], [:] as [String: Any],
            ["step": "page_html_loaded"], ["pageId": pageId],
            message("page_removed"), message("auth_success"), ["step": 1, "pageId": pageId],
            ["step": "page_html_loaded", "pageId": "page zzyzx"], ["step": "page_html_loaded", "pageId": 7],
            message("client_sdk_loaded", ["version": 150]), message("client_sdk_loaded", ["version": NSNull()]),
            message("client_sdk_loaded", ["durationMs": -1]),
            message("client_sdk_loaded", ["durationMs": Standalone3DSStepBridge.maxDurationMs + 1]),
            message("client_sdk_loaded", ["durationMs": "320"]), message("client_sdk_loaded", ["durationMs": 0.5])
        ]

        for body in bodies {
            bridge.handle(body)
        }

        XCTAssertEqual(telemetry.steps, [])
        XCTAssertEqual(delivered, 0)
        XCTAssertEqual(progress, 0)
        XCTAssertEqual(loading.calls, 0)
        XCTAssertFalse(coordinator.isLoading)
        XCTAssertNotNil(coordinator.payment)
    }

    func testDurationAtItsBounds_IsKept() {
        let coordinator = coordinator()
        let bridge = Standalone3DSStepBridge(coordinator)

        bridge.handle(message("client_sdk_loaded", ["durationMs": 0]))
        bridge.handle(message("client_sdk_loaded", ["durationMs": Standalone3DSStepBridge.maxDurationMs]))

        XCTAssertEqual(telemetry.steps.map(\.fields.durationMs), [0, Int64(Standalone3DSStepBridge.maxDurationMs)])
    }

    func testBodyCarryingAnEventOrChargeId_ChangesNothingOnTheCoordinator() throws {
        var results: [Result<Standalone3DSResult, Standalone3DSError>] = []
        let coordinator = Standalone3DSWidget.Coordinator(completion: { results.append($0) }, loadingDelegate: loading,
                                                          isAppInBackground: { false })
        coordinator.payment = SdkTelemetry.startPayment(.standalone3ds)
        coordinator.steps = SdkTelemetry.startSteps(coordinator.payment)
        let bridge = Standalone3DSStepBridge(coordinator)
        let extra: [String: Any] = ["event": "chargeAuthSuccess", "charge3dsId": "id_bridge", "status": "success"]

        bridge.handle(message("page_html_loaded", extra))
        bridge.handle(extra)

        XCTAssertEqual(results.count, 0)
        XCTAssertEqual(loading.calls, 0)
        XCTAssertNotNil(coordinator.payment)
        XCTAssertFalse(coordinator.hasEnded)
        XCTAssertEqual(telemetry.steps, [.init(name: .pageHtmlLoaded, seq: 1, fields: .init(pageId: pageId))])
        XCTAssertFalse(String(describing: telemetry.events).contains("id_bridge"))

        coordinator.handleMessage(["event": "error"])

        XCTAssertEqual(try results.last?.get().charge3dsId, "")
    }

    func testErrorNameOutsideTheList_GivesOther() {
        let coordinator = coordinator()
        let bridge = Standalone3DSStepBridge(coordinator)

        for name in ["Error", "TypeError", "ReferenceError", "RangeError", "SyntaxError"] {
            bridge.handle(message("load_failed", ["errorName": name]))
        }
        for name: Any in ["EvalError", "typeerror", "Card declined for zzyzx", "", 7] {
            bridge.handle(message("load_failed", ["errorName": name]))
        }
        bridge.handle(message("load_failed"))

        XCTAssertEqual(telemetry.steps.map(\.fields.errorName), [
            "Error", "TypeError", "ReferenceError", "RangeError", "SyntaxError", "other", "other", "other", "other", "other", "other"
        ])
        XCTAssertFalse(String(describing: telemetry.events).contains("zzyzx"))
    }

    func testPageIdInUpperCase_IsReportedInLowerCase() {
        let coordinator = coordinator()

        Standalone3DSStepBridge(coordinator).handle(["step": "load_called", "pageId": pageId.uppercased()])

        XCTAssertEqual(telemetry.steps.map(\.fields.pageId), [pageId])
    }

    func testNoTrail_NoStep() {
        let coordinator = coordinator(withTrail: false)
        let bridge = Standalone3DSStepBridge(coordinator)

        bridge.handle(message("page_html_loaded"))
        bridge.handle(message("load_failed", ["errorName": "Error"]))

        XCTAssertEqual(telemetry.steps, [])
        XCTAssertEqual(telemetry.payments, [.started(.standalone3ds)])
    }

    func testReleasedCoordinator_NoStep() throws {
        var coordinator: Standalone3DSWidget.Coordinator? = coordinator()
        let bridge = Standalone3DSStepBridge(try XCTUnwrap(coordinator))
        coordinator = nil

        bridge.handle(message("page_html_loaded"))

        XCTAssertEqual(telemetry.steps, [])
    }

    func testErrorDetail_MapsItsCodes() {
        let coordinator = coordinator()
        let bridge = Standalone3DSStepBridge(coordinator)

        bridge.handle(message("error_detail", ["errorCode": "authentication_failed", "processCode": "402"]))
        bridge.handle(message("error_detail", ["errorCode": "service_unreachable"]))
        bridge.handle(message("error_detail", ["processCode": "E-1.2"]))

        XCTAssertEqual(telemetry.steps, [
            .init(name: .errorDetail, seq: 1,
                  fields: .init(pageId: pageId, errorCode3ds: "authentication_failed", processCode3ds: "402")),
            .init(name: .errorDetail, seq: 2, fields: .init(pageId: pageId, errorCode3ds: "service_unreachable")),
            .init(name: .errorDetail, seq: 3, fields: .init(pageId: pageId, processCode3ds: "E-1.2"))
        ])
    }

    func testErrorDetailWithoutACodeOrAMessage_GivesNoStep() {
        let coordinator = coordinator()
        let bridge = Standalone3DSStepBridge(coordinator)
        let bodies: [[String: Any]] = [
            [:], ["errorCode": "", "processCode": ""], ["errorCode": 402, "processCode": NSNull()],
            ["errorCode": "Card declined for zzyzx", "processCode": "https://example.com/?q=zzyzx"],
            ["errorCode": String(repeating: "z", count: 65)], ["errorCode": "stale_session\n"],
            ["description": "zzyzx", "error_description": "zzyzx"], ["message": ""], ["message": " \n\t "], ["message": 7],
            ["message": ["zzyzx"]], ["message": NSNull()]
        ]

        for body in bodies {
            bridge.handle(message("error_detail", body))
        }

        XCTAssertEqual(telemetry.steps, [])
        XCTAssertEqual(delivered, 0)
        XCTAssertEqual(loading.calls, 0)
    }

    func testErrorDetail_KeepsAValidCodeAndTheMessage_AndIgnoresOtherTextAndABadCode() {
        let coordinator = coordinator()
        let bridge = Standalone3DSStepBridge(coordinator)
        let body: [String: Any] = [
            "errorCode": "stale_session", "processCode": "declined: zzyzx", "message": " Not authenticated\n", "description": "zzyzx",
            "gateway_specific_description": "zzyzx", "errorName": "TypeError", "version": "v1.150.2", "durationMs": 320
        ]

        bridge.handle(message("error_detail", body))
        bridge.handle(message("load_called", ["errorCode": "stale_session", "processCode": "402", "message": "Not authenticated"]))

        XCTAssertEqual(telemetry.steps.map(\.fields), [
            .init(pageId: pageId, errorCode3ds: "stale_session", errorMessage3ds: "Not authenticated"), .init(pageId: pageId)
        ])
        XCTAssertFalse(String(describing: telemetry.events).contains("zzyzx"))
    }

    func testErrorDetailMessage_IsCutAt200() {
        let coordinator = coordinator()
        let bridge = Standalone3DSStepBridge(coordinator)

        bridge.handle(message("error_detail", ["message": String(repeating: "a", count: 201)]))
        bridge.handle(message("error_detail", ["message": String(repeating: "b", count: 200)]))
        bridge.handle(message("error_detail", ["errorCode": "stale_session", "message": 7]))

        XCTAssertEqual(telemetry.steps.map(\.fields), [
            .init(pageId: pageId, errorMessage3ds: String(repeating: "a", count: 200)),
            .init(pageId: pageId, errorMessage3ds: String(repeating: "b", count: 200)),
            .init(pageId: pageId, errorCode3ds: "stale_session")
        ])
    }

    func testThePageScripts_PostTheCodesAndTheDescriptionOfAClientSdkError_AndNoOtherText() throws {
        let coordinator = coordinator()
        let bridge = Standalone3DSStepBridge(coordinator)
        let canvas = """
            window.paydock = {};
            var handlers = [];
            var canvas3ds = { on: function (event, handler) { if (event === "error") { handlers.push(handler); } } };
            """
        let errors = """
            var text = { error_description: "Not authenticated", gateway_specific_description: "zzyzx", description: "zzyzx" };
            handlers[0]({ charge_3ds_id: "id_zzyzx", error: Object.assign({ error_code: "authentication_failed",
                                                                         process_error_code: "402" }, text) });
            handlers[0]({ error: Object.assign({ error_code: "service_unreachable" }, text) });
            handlers[0]({ error: text });
            handlers[0]({ error: { error_code: 402, process_error_code: {} } });
            handlers[0](undefined);
            """

        let posted = try postedByThePage(afterTheFirstBlock: canvas, afterTheSecondBlock: errors)
        posted.forEach(bridge.handle)

        XCTAssertEqual(telemetry.steps.filter { $0.name == .errorDetail }.map(\.fields), [
            .init(pageId: pageId, errorCode3ds: "authentication_failed", processCode3ds: "402", errorMessage3ds: "Not authenticated"),
            .init(pageId: pageId, errorCode3ds: "service_unreachable", errorMessage3ds: "Not authenticated"),
            .init(pageId: pageId, errorMessage3ds: "Not authenticated")
        ])
        XCTAssertEqual(posted.count, 6)
        XCTAssertFalse(String(describing: posted).contains("zzyzx"))
    }

    private func errorDetails(for errors: [String]) throws -> [TelemetryEvent.StepFields] {
        let coordinator = coordinator()
        let bridge = Standalone3DSStepBridge(coordinator)
        let canvas = """
            window.paydock = {};
            var handlers = [];
            var canvas3ds = { on: function (event, handler) { if (event === "error") { handlers.push(handler); } } };
            """
        let emitted = errors.map { "handlers[0]({ charge_3ds_id: 'id_zzyzx', error: \($0) });" }.joined(separator: "\n")

        let posted = try postedByThePage(afterTheFirstBlock: canvas, afterTheSecondBlock: emitted)
        posted.forEach(bridge.handle)

        XCTAssertFalse(String(describing: posted).contains("zzyzx"))
        return telemetry.steps.filter { $0.name == .errorDetail }.map(\.fields)
    }

    func testThePageScripts_ReadTheCodesAndTheMessageOfARawApiRejection() throws {
        let fields = try errorDetails(for: [
            "{ code: 'token_inactive', message: 'Token inactive' }",
            """
            { code: 'gateway_rejected', message: 'Rejected',
              details: { messages: [{ gateway_specific_code: '402', gateway_specific_description: 'zzyzx' },
                                    { gateway_specific_code: 'second' }] } }
            """,
            "{ details: { messages: [{ gateway_specific_code: 'E-1.2' }] } }"
        ])

        XCTAssertEqual(fields, [
            .init(pageId: pageId, errorCode3ds: "token_inactive", errorMessage3ds: "Token inactive"),
            .init(pageId: pageId, errorCode3ds: "gateway_rejected", processCode3ds: "402", errorMessage3ds: "Rejected"),
            .init(pageId: pageId, processCode3ds: "E-1.2")
        ])
    }

    func testThePageScripts_PreferTheMappedCodesOverTheRawOnes() throws {
        let raw = "code: 'raw_code', details: { messages: [{ gateway_specific_code: 'raw_gateway' }] }"
        let fields = try errorDetails(for: [
            "{ error_code: 'authentication_failed', process_error_code: '402', \(raw) }",
            "{ error_code: 'authentication_failed', \(raw) }",
            "{ process_error_code: '402', \(raw) }"
        ])

        XCTAssertEqual(fields, [
            .init(pageId: pageId, errorCode3ds: "authentication_failed", processCode3ds: "402"),
            .init(pageId: pageId, errorCode3ds: "authentication_failed", processCode3ds: "raw_gateway"),
            .init(pageId: pageId, errorCode3ds: "raw_code", processCode3ds: "402")
        ])
    }

    func testThePageScripts_WithOddRawDetails_StillReportTheCode() throws {
        let details = [
            "undefined", "null", "'zzyzx'", "7", "{}", "{ messages: null }", "{ messages: [] }", "{ messages: 'zzyzx' }",
            "{ messages: 7 }", "{ messages: {} }", "{ messages: [null] }", "{ messages: ['zzyzx'] }",
            "{ messages: [{ gateway_specific_code: 402 }] }", "{ messages: [{ gateway_specific_description: 'zzyzx' }] }"
        ]

        let fields = try errorDetails(for: details.map { "{ code: 'token_inactive', details: \($0) }" })

        XCTAssertEqual(fields, Array(repeating: .init(pageId: pageId, errorCode3ds: "token_inactive"), count: details.count))
    }

    func testThePageScripts_ReadTheDescription_ThenTheMessage() throws {
        let fields = try errorDetails(for: [
            "{ error_description: 'Not authenticated', message: 'other' }", "{ error_description: 7, message: 'Fallback' }",
            "new Error('Something broke')", "new TypeError(' padded ')", "{ code: 'token_inactive', message: '' }",
            "{ message: '   ' }"
        ])

        XCTAssertEqual(fields, [
            .init(pageId: pageId, errorMessage3ds: "Not authenticated"), .init(pageId: pageId, errorMessage3ds: "Fallback"),
            .init(pageId: pageId, errorMessage3ds: "Something broke"), .init(pageId: pageId, errorMessage3ds: "padded"),
            .init(pageId: pageId, errorCode3ds: "token_inactive")
        ])
    }

    func testThePageScripts_WithoutACodeOrAMessage_PostNoErrorDetailAndNoText() throws {
        let fields = try errorDetails(for: [
            "{ message: 7 }", "{ message: { text: 'zzyzx' } }", "'zzyzx'", "{ code: 402 }", "{ code: { text: 'zzyzx' } }",
            "{ error_description: ['zzyzx'], gateway_specific_description: 'zzyzx', description: 'zzyzx' }", "undefined", "null"
        ])

        XCTAssertEqual(fields, [])
    }

    func testTheErrorListener_IsInTheSecondBlock_AndTheInlineScriptKeepsItsOwn() throws {
        let html = Standalone3DSWidget.html("token")
        let start = try XCTUnwrap(html.range(of: "const watchEvent = (event) => {"))
        let end = try XCTUnwrap(html.range(of: "canvas3ds.load();"))
        let inline = html[start.lowerBound..<end.upperBound]

        XCTAssertEqual(inline.components(separatedBy: "\n").count, 38)
        XCTAssertEqual(inline.components(separatedBy: "canvas3ds.on(").count - 1, 1)
        XCTAssertEqual(inline.components(separatedBy: "postMessage(").count - 1, 1)
        XCTAssertEqual(inline.components(separatedBy: "watchEvent(\"").count - 1, 8)
        XCTAssertFalse(inline.contains("error_detail") || inline.contains("error_code"))
        XCTAssertTrue(Standalone3DSStepBridge.clientSdkScript.contains("canvas3ds.on(\"error\", function (data) {"))
        XCTAssertFalse(Standalone3DSStepBridge.pageStartScript.contains("canvas3ds"))
        XCTAssertEqual(html.components(separatedBy: "canvas3ds.on(").count - 1, 2)
    }
}
