//
//  Standalone3DSStepTests.swift
//  MobileSDK
//
//  Copyright © 2026 Paydock Ltd.

import XCTest
import SwiftUI
import WebKit
@testable import MobileSDK
import PaydockTelemetry

@MainActor
final class Standalone3DSStepTests: XCTestCase {

    private let telemetry = RecordingTelemetry()

    override func setUp() {
        super.setUp()
        MobileSDK.shared.configureMobileSDK(config: .init(environment: .sandbox))
        telemetry.bindAsCurrent()
    }

    override func tearDown() {
        RecordingTelemetry.unbind()
        super.tearDown()
    }

    override static func tearDown() {
        RunLoop.main.run(until: Date().addingTimeInterval(2.0))
        super.tearDown()
    }

    private static let timedOut = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, userInfo: [
        NSURLErrorFailingURLErrorKey: URL(string: "https://acs.example.com/challenge/path?session=xyzzy") as Any,
        NSLocalizedDescriptionKey: "The request timed out for John"
    ])

    private var widgetFailures: [TelemetryEvent.StepFields] {
        telemetry.steps.filter { $0.name == .widgetFailed }.map(\.fields)
    }

    private func coordinatorWithTrail(
        tokenId: String? = nil, clientSdkHost: String? = nil, inBackground: Bool = false,
        completion: @escaping (Result<Standalone3DSResult, Standalone3DSError>) -> Void = { _ in }
    ) -> Standalone3DSWidget.Coordinator {
        let coordinator = Standalone3DSWidget.Coordinator(completion: completion, charge3dsId: tokenId,
                                                          clientSdkHost: clientSdkHost, isAppInBackground: { inBackground })
        coordinator.payment = SdkTelemetry.startPayment(.standalone3ds, charge3dsId: coordinator.tokenCharge3dsId)
        coordinator.steps = SdkTelemetry.startSteps(coordinator.payment)
        return coordinator
    }

    private static func webView(in view: UIView) -> WKWebView? {
        (view as? WKWebView) ?? view.subviews.lazy.compactMap { webView(in: $0) }.first
    }

    func testHostedValidToken_TheTrailHasItsAttemptsId() throws {
        let decoded = Decoded3DSToken(content: "<div></div>", format: .standalone3ds, charge3dsId: "id_1")
        let token = try JSONEncoder().encode(decoded).base64EncodedString()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 640))
        window.rootViewController = UIHostingController(rootView: Standalone3DSWidget(config: ThreeDSConfig(token: token)) { _ in })
        window.isHidden = false
        window.layoutIfNeeded()
        window.rootViewController?.view.layoutIfNeeded()
        defer { window.isHidden = true }
        let webView = try XCTUnwrap(Self.webView(in: window))
        let coordinator = try XCTUnwrap(webView.navigationDelegate as? Standalone3DSWidget.Coordinator)

        coordinator.webView(webView, didStartProvisionalNavigation: nil)

        XCTAssertEqual(telemetry.paymentIds.count, 1)
        let first = try XCTUnwrap(telemetry.stepEvents.first)
        XCTAssertEqual(first.paymentId, telemetry.paymentIds.first)
        XCTAssertEqual(first.widget, SdkWidget.standalone3ds.rawValue)
        XCTAssertEqual(first.step.name, .pageLoadStarted)
        XCTAssertEqual(first.step.seq, 1)
        XCTAssertEqual(first.step.fields, .init(count: 1))
        XCTAssertEqual(first.step.charge3dsId, "id_1")
    }

    func testTwoProvisionalStarts_GiveCountsOneAndTwo() {
        let coordinator = coordinatorWithTrail()

        coordinator.webView(WKWebView(), didStartProvisionalNavigation: nil)
        coordinator.webView(WKWebView(), didStartProvisionalNavigation: nil)

        XCTAssertEqual(telemetry.steps, [
            .init(name: .pageLoadStarted, seq: 1, fields: .init(count: 1)),
            .init(name: .pageLoadStarted, seq: 2, fields: .init(count: 2))
        ])
        XCTAssertTrue(coordinator.isLoading)
    }

    func testEachTrail_CountsItsOwnLoads() {
        coordinatorWithTrail().webView(WKWebView(), didStartProvisionalNavigation: nil)
        coordinatorWithTrail().webView(WKWebView(), didStartProvisionalNavigation: nil)

        XCTAssertEqual(telemetry.steps.map(\.fields.count), [1, 1])
        XCTAssertEqual(Set(telemetry.stepEvents.map(\.paymentId)).count, 2)
    }

    func testDidFinish_GivesPageFinished() {
        let coordinator = coordinatorWithTrail()

        coordinator.webView(WKWebView(), didStartProvisionalNavigation: nil)
        coordinator.webView(WKWebView(), didFinish: nil)

        XCTAssertEqual(telemetry.steps.last, .init(name: .pageFinished, seq: 2, fields: .init()))
        XCTAssertTrue(coordinator.isLoaded)
    }

    func testAChargeIdFirstSeenOnAnEvent_IsOnTheStepsAfterIt() {
        let coordinator = coordinatorWithTrail()

        coordinator.webView(WKWebView(), didStartProvisionalNavigation: nil)
        coordinator.handleMessage(["event": "chargeAuthChallenge", "charge3dsId": ""])
        coordinator.handleMessage(["event": "chargeAuthChallenge", "charge3dsId": "id_a"])
        coordinator.handleMessage(["event": "chargeAuthChallenge", "charge3dsId": "id_b"])
        coordinator.webView(WKWebView(), didFinish: nil)

        XCTAssertEqual(telemetry.stepEvents.map(\.step.charge3dsId), [nil, nil, "id_a", "id_a", "id_a"])
    }

    func testTheTokensChargeId_IsOnEveryStep_AnEventIdChangesNothing() {
        let coordinator = coordinatorWithTrail(tokenId: "id_token")

        coordinator.webView(WKWebView(), didStartProvisionalNavigation: nil)
        coordinator.handleMessage(["event": "chargeAuthChallenge", "charge3dsId": "id_other"])
        coordinator.webView(WKWebView(), didFinish: nil)

        XCTAssertEqual(telemetry.stepEvents.map(\.step.charge3dsId), ["id_token", "id_token", "id_token"])
    }

    func testStepsFollowTheFinish_OnTheSameTrail() {
        let coordinator = coordinatorWithTrail()

        coordinator.handleMessage(["event": "chargeAuthSuccess", "charge3dsId": "id_1"])
        coordinator.webView(WKWebView(), didFinish: nil)

        XCTAssertNil(coordinator.payment)
        XCTAssertEqual(telemetry.steps, [
            .init(name: .authSuccess, seq: 1, fields: .init(terminalIndex: 1)),
            .init(name: .pageFinished, seq: 2, fields: .init())
        ])
        XCTAssertEqual(telemetry.stepEvents.first?.paymentId, telemetry.paymentIds.first)
    }

    func testACoordinatorBuiltDirectly_ReportsNoStep() {
        let coordinator = Standalone3DSWidget.Coordinator(completion: { _ in }, isAppInBackground: { false })
        coordinator.payment = SdkTelemetry.startPayment(.standalone3ds)

        coordinator.webView(WKWebView(), didStartProvisionalNavigation: nil)
        coordinator.handleMessage(["event": "chargeAuthChallenge", "charge3dsId": "id_1"])
        coordinator.webView(WKWebView(), didFinish: nil)

        XCTAssertEqual(telemetry.steps, [])
        XCTAssertEqual(telemetry.payments, [.started(.standalone3ds)])
    }

    func testInactiveTelemetry_HasNoTrailAndNoStep() {
        let inactive = RecordingTelemetry(isActive: false)
        inactive.bindAsCurrent()
        let coordinator = coordinatorWithTrail()

        coordinator.webView(WKWebView(), didStartProvisionalNavigation: nil)
        coordinator.webView(WKWebView(), didFinish: nil)

        XCTAssertNil(coordinator.steps)
        XCTAssertEqual(inactive.events, [])
    }

    func testEachProgressMessage_GivesItsStep_InMessageOrder() {
        let coordinator = coordinatorWithTrail()

        coordinator.handleMessage(["event": "chargeAuthInfo"])
        coordinator.handleMessage(["event": "chargeAuthChallenge", "charge3dsId": "id_1"])
        coordinator.handleMessage(["event": "chargeAuthChallengeLoaded", "charge3dsId": "id_1", "reason": "timeout"])
        coordinator.handleMessage(["event": "chargeAuthChallengeCompleted", "charge3dsId": "id_1", "source": "callback"])
        coordinator.handleMessage(["event": "chargeAuthDecoupled", "charge3dsId": "id_1"])

        XCTAssertEqual(telemetry.steps, [
            .init(name: .authInfo, seq: 1, fields: .init()),
            .init(name: .challengeStarted, seq: 2, fields: .init()),
            .init(name: .challengeLoaded, seq: 3, fields: .init(reason: "timeout")),
            .init(name: .challengeCompleted, seq: 4, fields: .init(source: "callback")),
            .init(name: .decoupledStarted, seq: 5, fields: .init())
        ])
    }

    func testChallengeLoadedAndCompleted_CarryTheEnumRawValue() {
        let coordinator = coordinatorWithTrail()

        for reason in ["load", "timeout", "https://example.com/?a=b", nil] {
            var message: [String: Any] = ["event": "chargeAuthChallengeLoaded"]
            message["reason"] = reason
            coordinator.handleMessage(message)
        }
        for source in ["poll", "callback", "John Smith", nil] {
            var message: [String: Any] = ["event": "chargeAuthChallengeCompleted"]
            message["source"] = source
            coordinator.handleMessage(message)
        }

        XCTAssertEqual(telemetry.steps.map(\.fields.reason), ["load", "timeout", "unknown", "unknown", nil, nil, nil, nil])
        XCTAssertEqual(telemetry.steps.map(\.fields.source), [nil, nil, nil, nil, "poll", "callback", "unknown", "unknown"])
    }

    func testDecoupledStep_HoldsNoDescriptionText() {
        let coordinator = coordinatorWithTrail()

        coordinator.handleMessage(["event": "chargeAuthDecoupled", "charge3dsId": "id_1", "description": "Approve in your bank app"])

        XCTAssertEqual(telemetry.steps, [.init(name: .decoupledStarted, seq: 1, fields: .init())])
        XCTAssertFalse(String(describing: telemetry.events).contains("Approve"))
    }

    func testMessageWithoutItsChargeId_GivesNoProgressStep() {
        let coordinator = coordinatorWithTrail()

        coordinator.handleMessage(["event": "chargeAuthChallenge"])
        coordinator.handleMessage(["event": "chargeAuthDecoupled"])
        coordinator.handleMessage(["event": "somethingNew", "charge3dsId": "id_1"])

        XCTAssertEqual(telemetry.steps.filter { $0.name != .widgetFailed }, [])
    }

    func testProgressMessagesWithoutATrail_GiveNoStep() {
        let coordinator = Standalone3DSWidget.Coordinator(completion: { _ in }, isAppInBackground: { false })
        coordinator.payment = SdkTelemetry.startPayment(.standalone3ds)

        coordinator.handleMessage(["event": "chargeAuthInfo"])
        coordinator.handleMessage(["event": "chargeAuthChallenge", "charge3dsId": "id_1"])
        coordinator.handleMessage(["event": "chargeAuthChallengeLoaded", "charge3dsId": "id_1", "reason": "load"])
        coordinator.handleMessage(["event": "chargeAuthChallengeCompleted", "charge3dsId": "id_1", "source": "poll"])
        coordinator.handleMessage(["event": "chargeAuthDecoupled", "charge3dsId": "id_1"])

        XCTAssertEqual(telemetry.steps, [])
    }

    func testSuccess_GivesAuthSuccess_WithItsTerminalIndexAndStatus() {
        let coordinator = coordinatorWithTrail()

        coordinator.handleMessage(["event": "chargeAuthSuccess", "charge3dsId": "id_1", "status": "success"])

        XCTAssertEqual(telemetry.steps, [
            .init(name: .authSuccess, seq: 1, fields: .init(terminalIndex: 1, status3ds: "success"))
        ])
        XCTAssertEqual(telemetry.stepEvents.first?.step.charge3dsId, "id_1")
    }

    func testFinalEventsInARow_CountTheirTerminalIndex_AndThePaymentFinishesOnce() {
        let coordinator = coordinatorWithTrail()

        coordinator.handleMessage(["event": "chargeAuthSuccess", "charge3dsId": "id_1", "status": "success"])
        coordinator.handleMessage(["event": "chargeAuthReject", "charge3dsId": "id_1", "status": "error"])
        coordinator.handleMessage(["event": "error", "charge3dsId": "id_1", "status": "error"])

        XCTAssertEqual(telemetry.steps, [
            .init(name: .authSuccess, seq: 1, fields: .init(terminalIndex: 1, status3ds: "success")),
            .init(name: .authReject, seq: 2, fields: .init(terminalIndex: 2, status3ds: "error")),
            .init(name: .chargeError, seq: 3, fields: .init(terminalIndex: 3))
        ])
        XCTAssertEqual(telemetry.payments.count, 2)
        XCTAssertEqual(telemetry.payments.first, .started(.standalone3ds))
        XCTAssertTrue(telemetry.paymentsArePaired)
        XCTAssertEqual(Set(telemetry.stepEvents.map(\.paymentId)), Set(telemetry.paymentIds))
    }

    func testFinalEventWithoutAStatus_HasNoStatus() {
        let coordinator = coordinatorWithTrail()

        coordinator.handleMessage(["event": "chargeAuthReject", "charge3dsId": "id_1"])
        coordinator.handleMessage(["event": "chargeAuthSuccess", "charge3dsId": "id_1", "status": ""])

        XCTAssertEqual(telemetry.steps, [
            .init(name: .authReject, seq: 1, fields: .init(terminalIndex: 1)),
            .init(name: .authSuccess, seq: 2, fields: .init(terminalIndex: 2))
        ])
    }

    func testChargeErrorWithoutAChargeId_CarriesTheTrails() {
        let coordinator = coordinatorWithTrail(tokenId: "id_token")

        coordinator.handleMessage(["event": "chargeError"])

        XCTAssertEqual(telemetry.steps, [.init(name: .chargeError, seq: 1, fields: .init(terminalIndex: 1))])
        XCTAssertEqual(telemetry.stepEvents.first?.step.charge3dsId, "id_token")
    }

    func testProgressSteps_DoNotCountAsTerminal() {
        let coordinator = coordinatorWithTrail()

        coordinator.handleMessage(["event": "chargeAuthChallenge", "charge3dsId": "id_1"])
        coordinator.handleMessage(["event": "chargeAuthSuccess", "charge3dsId": "id_1"])

        XCTAssertEqual(telemetry.steps.map(\.fields.terminalIndex), [nil, 1])
    }

    func testStatusOutsideTheParsedSet_IsLeftOut() {
        let coordinator = coordinatorWithTrail()

        for status in ["SUCCESS", "pending", "rejected", "Declined by the issuer", "https://example.com/?a=b"] {
            coordinator.handleMessage(["event": "chargeAuthReject", "charge3dsId": "id_1", "status": status])
        }

        XCTAssertEqual(telemetry.steps.map(\.fields.status3ds), ["success", "pending", "rejected", nil, nil])
    }

    func testFinalEventWithoutItsChargeId_GivesNoResultStep() {
        let coordinator = coordinatorWithTrail()

        coordinator.handleMessage(["event": "chargeAuthSuccess", "status": "success"])
        coordinator.handleMessage(["event": "chargeAuthReject"])

        XCTAssertFalse(telemetry.steps.contains { [.authSuccess, .authReject].contains($0.name) })
    }

    func testFinalEventsWithoutATrail_GiveNoStep() {
        let coordinator = Standalone3DSWidget.Coordinator(completion: { _ in }, isAppInBackground: { false })
        coordinator.payment = SdkTelemetry.startPayment(.standalone3ds)

        coordinator.handleMessage(["event": "chargeAuthSuccess", "charge3dsId": "id_1", "status": "success"])
        coordinator.handleMessage(["event": "chargeAuthReject", "charge3dsId": "id_1"])
        coordinator.handleMessage(["event": "error"])

        XCTAssertEqual(telemetry.steps, [])
    }

    func testEachFailurePath_GivesOneWidgetFailed_WithItsCode() {
        let mapping = "STANDALONE_3DS_RESPONSE_MAPPING_FAILED"
        let webView = "STANDALONE_3DS_WEBVIEW_FAILED"
        let paths: [(code: String, run: (Standalone3DSWidget.Coordinator) -> Void)] = [
            (mapping, { $0.handleMessage("not a message") }),
            (mapping, { $0.handleMessage(["event": "chargeAuthSuccess"]) }),
            (webView, { $0.webView(WKWebView(), didFail: nil, withError: Self.timedOut) }),
            (webView, { $0.webView(WKWebView(), didFailProvisionalNavigation: nil, withError: Self.timedOut) }),
            (webView, { $0.webViewWebContentProcessDidTerminate(WKWebView()) })
        ]

        for path in paths {
            path.run(coordinatorWithTrail())
        }

        XCTAssertEqual(widgetFailures.map(\.errorCode), paths.map(\.code))
        XCTAssertEqual(widgetFailures.map(\.terminalIndex), [1, 1, 1, 1, 1])
        XCTAssertEqual(Set(telemetry.stepEvents.map(\.paymentId)).count, paths.count)
    }

    func testTimedOutNavigation_GivesTheHostOnlyAndTimeout() {
        let coordinator = coordinatorWithTrail(inBackground: true)

        coordinator.webView(WKWebView(), didFailProvisionalNavigation: nil, withError: Self.timedOut)

        XCTAssertEqual(widgetFailures, [
            .init(errorCode: "STANDALONE_3DS_WEBVIEW_FAILED", serverAddress: "acs.example.com", errorType: .timeout,
                  terminalIndex: 1, inBackground: true)
        ])
        let recorded = String(describing: telemetry.events)
        for text in ["challenge", "session", "xyzzy", "John", "https"] {
            XCTAssertFalse(recorded.contains(text), text)
        }
    }

    func testWebContentProcessTermination_HasNoHost_AndAnUnknownType() {
        coordinatorWithTrail().webViewWebContentProcessDidTerminate(WKWebView())

        XCTAssertEqual(widgetFailures, [
            .init(errorCode: "STANDALONE_3DS_WEBVIEW_FAILED", errorType: .unknown, terminalIndex: 1, inBackground: false)
        ])
    }

    func testMappingFailure_HasNoHostAndNoErrorType() {
        coordinatorWithTrail(inBackground: true).handleMessage(["event": "chargeAuthReject"])

        XCTAssertEqual(widgetFailures, [.init(errorCode: "STANDALONE_3DS_RESPONSE_MAPPING_FAILED", terminalIndex: 1)])
    }

    func testClientSdkLoadFailure_GivesItsStep_ThenWidgetFailed() {
        let coordinator = coordinatorWithTrail(clientSdkHost: "widget.example.com")

        coordinator.handleMessage(["event": "clientSdkLoadFailed"])

        XCTAssertEqual(telemetry.steps, [
            .init(name: .clientSdkLoadFailed, seq: 1, fields: .init(serverAddress: "widget.example.com")),
            .init(name: .widgetFailed, seq: 2,
                  fields: .init(errorCode: "STANDALONE_3DS_WEBVIEW_FAILED", serverAddress: "widget.example.com",
                                errorType: .unknown, terminalIndex: 1, inBackground: false))
        ])
    }

    func testSuccessThenDidFail_GivesTheNextTerminalIndex_AndTheMerchantReceivesBoth() {
        var delivered: [Result<Standalone3DSResult, Standalone3DSError>] = []
        let coordinator = coordinatorWithTrail { delivered.append($0) }

        coordinator.handleMessage(["event": "chargeAuthSuccess", "charge3dsId": "id_1"])
        coordinator.webView(WKWebView(), didFail: nil, withError: Self.timedOut)

        XCTAssertEqual(telemetry.steps.map(\.name), [.authSuccess, .widgetFailed])
        XCTAssertEqual(telemetry.steps.map(\.fields.terminalIndex), [1, 2])
        XCTAssertEqual(delivered.count, 2)
        XCTAssertEqual(try? delivered.first?.get().event, .chargeAuthSuccess)
        XCTAssertEqual(telemetry.payments.count, 2)
        XCTAssertEqual(Set(telemetry.stepEvents.map(\.paymentId)), Set(telemetry.paymentIds))
    }

    func testBackgroundAndForeground_GiveTheirStepsBeforeAFinalEvent_AndNothingAfter() {
        let coordinator = coordinatorWithTrail()

        coordinator.appDidEnterBackground()
        coordinator.appWillEnterForeground()
        coordinator.handleMessage(["event": "chargeAuthSuccess", "charge3dsId": "id_1", "status": "success"])
        coordinator.appDidEnterBackground()
        coordinator.appWillEnterForeground()

        XCTAssertEqual(telemetry.steps.map(\.name), [.appBackgrounded, .appForegrounded, .authSuccess])
        XCTAssertEqual(telemetry.steps.map { $0.fields.durationMs != nil }, [false, true, false])
    }

    func testBackgroundAndForeground_WithoutATrailOrAnObserver_GiveNoStep() {
        let direct = Standalone3DSWidget.Coordinator(completion: { _ in })
        let unobserved = coordinatorWithTrail()

        direct.appDidEnterBackground()
        direct.appWillEnterForeground()
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)

        let paymentId = unobserved.steps?.paymentId
        XCTAssertNotNil(paymentId)
        XCTAssertEqual(telemetry.stepEvents.filter { $0.paymentId == paymentId }.map(\.step.name), [])
    }

    func testRemoval_GivesOneWidgetRemoved_LeavesTheAttemptOpen_AndAResultStillFollows() {
        let coordinator = coordinatorWithTrail()

        Standalone3DSWidget.dismantleUIView(UIView(), coordinator: coordinator)
        Standalone3DSWidget.dismantleUIView(UIView(), coordinator: coordinator)
        coordinator.appDidEnterBackground()
        coordinator.appWillEnterForeground()

        XCTAssertEqual(telemetry.steps, [.init(name: .widgetRemoved, seq: 1, fields: .init())])
        XCTAssertEqual(telemetry.payments, [.started(.standalone3ds)])
        XCTAssertNotNil(coordinator.payment)

        coordinator.handleMessage(["event": "chargeAuthSuccess", "charge3dsId": "id_1", "status": "success"])

        XCTAssertEqual(telemetry.steps.map(\.name), [.widgetRemoved, .authSuccess])
        XCTAssertEqual(telemetry.steps.map(\.fields.terminalIndex), [nil, 1])
        XCTAssertEqual(telemetry.payments, [.started(.standalone3ds), .finished(.standalone3ds, .success, nil)])
    }

    func testRemoval_WithoutATrail_InsideTheCallbackOrAfterTheFinish_GivesNoStep() {
        var removeInCallback: (() -> Void)?
        let coordinator = coordinatorWithTrail { _ in removeInCallback?() }
        removeInCallback = { Standalone3DSWidget.dismantleUIView(UIView(), coordinator: coordinator) }

        Standalone3DSWidget.dismantleUIView(UIView(), coordinator: Standalone3DSWidget.Coordinator(completion: { _ in }))
        coordinator.handleMessage(["event": "chargeAuthSuccess", "charge3dsId": "id_1", "status": "success"])
        Standalone3DSWidget.dismantleUIView(UIView(), coordinator: coordinator)

        XCTAssertEqual(telemetry.steps.map(\.name), [.authSuccess])
    }

    func testCancelledNavigation_GivesNoStep() {
        let coordinator = coordinatorWithTrail()
        let cancelled = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)

        coordinator.webView(WKWebView(), didFail: nil, withError: cancelled)
        coordinator.webView(WKWebView(), didFailProvisionalNavigation: nil, withError: cancelled)

        XCTAssertEqual(telemetry.steps, [])
    }

    func testEndingTheSessionTwice_GivesOneWidgetFailed() {
        let coordinator = coordinatorWithTrail()

        coordinator.webViewWebContentProcessDidTerminate(WKWebView())
        coordinator.webViewWebContentProcessDidTerminate(WKWebView())
        coordinator.handleMessage(["event": "clientSdkLoadFailed"])

        XCTAssertEqual(telemetry.steps.map(\.name), [.widgetFailed, .clientSdkLoadFailed])
    }

    func testFailuresWithoutATrail_GiveNoStep() {
        let coordinator = Standalone3DSWidget.Coordinator(completion: { _ in }, clientSdkHost: "widget.example.com",
                                                          isAppInBackground: { false })
        coordinator.payment = SdkTelemetry.startPayment(.standalone3ds)

        coordinator.handleMessage("not a message")
        coordinator.handleMessage(["event": "chargeAuthSuccess"])
        coordinator.webView(WKWebView(), didFail: nil, withError: Self.timedOut)
        coordinator.webView(WKWebView(), didFailProvisionalNavigation: nil, withError: Self.timedOut)
        coordinator.handleMessage(["event": "clientSdkLoadFailed"])

        XCTAssertEqual(telemetry.steps, [])
    }

    func testHtml_HasThePageStepBlocksAroundTheUnchangedClientSdkScripts() throws {
        let html = Standalone3DSWidget.html("token")
        let first = try XCTUnwrap(html.range(of: Standalone3DSStepBridge.pageStartScript))
        let second = try XCTUnwrap(html.range(of: Standalone3DSStepBridge.clientSdkScript))
        guard first.upperBound < second.lowerBound else {
            return XCTFail("the page-start block is not before the Client SDK block")
        }
        let between = html[first.upperBound..<second.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        let inlineStart = try XCTUnwrap(between.range(of: "    } else {\n"))
        let inlineEnd = try XCTUnwrap(between.range(of: "\n    }\n</script>", options: .backwards))
        let inline = String(between[inlineStart.upperBound..<inlineEnd.lowerBound])

        XCTAssertEqual(between, ClientSdkPage.scripts(clientSdkUrl: Constants.clientSdkUrlString, inlineScript: inline))
        XCTAssertTrue(between.hasPrefix("<script>\n    var clientSdkLoadFailedReported"))
        XCTAssertTrue(inline.contains("const watchEvent = (event) => {"))
        XCTAssertTrue(inline.contains("canvas3ds.load();"))
        XCTAssertFalse(inline.contains(Standalone3DSStepBridge.handlerName))
        for block in [Standalone3DSStepBridge.pageStartScript, Standalone3DSStepBridge.clientSdkScript] {
            XCTAssertFalse(block.contains("PayDockMobileSDK.") || block.contains("PayDockMobileSDK["))
        }
        XCTAssertEqual(html.components(separatedBy: "<script").count - 1, 5)
    }

    func testOtherWidgetPages_DoNotUseTheStepBridge() {
        let clickToPay = ClickToPayWidget(config: ClickToPayWidgetConfig(serviceId: "s", accessToken: "a", meta: nil),
                                          completion: { _ in })
            .html(serviceId: "s", accessToken: "a", meta: nil)

        for page in [clickToPay, MPGS3DSWidget.html("token")] {
            XCTAssertFalse(page.contains(Standalone3DSStepBridge.handlerName))
            XCTAssertFalse(page.contains("paydockPostStep"))
        }
        XCTAssertTrue(Standalone3DSWidget.html("token").contains(Standalone3DSStepBridge.handlerName))
    }
}

private extension RecordingTelemetry {
    struct StepEvent {
        let widget: String
        let paymentId: String
        let step: TelemetryEvent.Step
    }

    var stepEvents: [StepEvent] {
        events.compactMap { event in
            guard case let .paymentStep(widget, paymentId, step) = event else {
                return nil
            }
            return StepEvent(widget: widget, paymentId: paymentId, step: step)
        }
    }
}
