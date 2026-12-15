//
//  SdkTelemetryStepTests.swift
//  MobileSDK
//
//  Copyright © 2026 Paydock Ltd.

import Foundation
import XCTest
@testable import MobileSDK
@testable import NetworkingLib
import PaydockTelemetry

final class SdkTelemetryStepTests: XCTestCase {

    private static let errorRes = ErrorRes(status: 400, error: .init(message: "Declined", code: "declined", details: nil),
                                           resource: nil, errorSummary: nil)

    private let telemetry = RecordingTelemetry()
    private var uptime: Int64 = 5_000

    func testInactive_GivesNoTrail_NoReport_AndDoesNotRunTheFields() {
        let inactive = RecordingTelemetry(isActive: false)
        var ran = false
        let attempt = SdkTelemetry.startPayment(.cardDetails, telemetry: inactive)
        XCTAssertNil(SdkTelemetry.startSteps(attempt))

        let trail = StepTrail(PaymentAttempt(widget: .cardDetails, id: "id_1"))
        SdkTelemetry.step(trail, .tokenRequestStarted, fields { ran = true }, telemetry: inactive)
        SdkTelemetry.stepFailed(trail, SilentFailure.afterpayNoPresenter, terminal: true, telemetry: inactive)
        SdkTelemetry.step(trail, .chargeError, terminal: true, telemetry: telemetry)

        XCTAssertFalse(ran)
        XCTAssertEqual(inactive.events, [])
        XCTAssertEqual(telemetry.steps.map(\.seq), [1], "an inactive call uses no sequence number")
        XCTAssertEqual(telemetry.steps.map(\.fields.terminalIndex), [1])
    }

    func testANilTrail_ReportsNothing_AndDoesNotRunTheFields() {
        var ran = false

        SdkTelemetry.step(nil, .tokenRequestStarted, fields { ran = true }, telemetry: telemetry)
        SdkTelemetry.stepFailed(nil, SilentFailure.afterpayNoPresenter, telemetry: telemetry)
        SdkTelemetry.noteStepCharge3dsId("id_a", on: nil)

        XCTAssertFalse(ran)
        XCTAssertEqual(telemetry.events, [])
    }

    func testSteps_CarryTheAttemptsWidgetAndIds_InSequence_WithTheElapsedUptime() throws {
        let attempt = SdkTelemetry.startPayment(.standalone3ds, charge3dsId: "id_1", telemetry: telemetry)
        let started = try XCTUnwrap(attempt)
        let trail = StepTrail(started, uptime: { self.uptime })

        SdkTelemetry.step(trail, .pageLoadStarted, TelemetryEvent.StepFields(count: 1), telemetry: telemetry)
        uptime += 120
        SdkTelemetry.step(trail, .pageFinished, telemetry: telemetry)
        uptime -= 10_000
        SdkTelemetry.step(trail, .authInfo, telemetry: telemetry)

        XCTAssertEqual(Array(telemetry.events.dropFirst()), [
            .paymentStep(widget: "Standalone3DSWidget", paymentId: started.id,
                         step: TelemetryEvent.Step(name: .pageLoadStarted, seq: 1, elapsedMs: 0, charge3dsId: "id_1",
                                                   fields: TelemetryEvent.StepFields(count: 1))),
            .paymentStep(widget: "Standalone3DSWidget", paymentId: started.id,
                         step: TelemetryEvent.Step(name: .pageFinished, seq: 2, elapsedMs: 120, charge3dsId: "id_1")),
            .paymentStep(widget: "Standalone3DSWidget", paymentId: started.id,
                         step: TelemetryEvent.Step(name: .authInfo, seq: 3, elapsedMs: 0, charge3dsId: "id_1"))
        ])
        XCTAssertTrue(telemetry.reports.dropFirst().allSatisfy { $0.site == nil })
    }

    func testStartSteps_TakesTheAttemptsWidgetAndIds() throws {
        let attempt = SdkTelemetry.startPayment(.standalone3ds, charge3dsId: "id_1", telemetry: telemetry)

        let trail = try XCTUnwrap(SdkTelemetry.startSteps(attempt))

        XCTAssertEqual(trail.widget, .standalone3ds)
        XCTAssertEqual(trail.paymentId, attempt?.id)
        XCTAssertEqual(trail.charge3dsId, "id_1")
        XCTAssertGreaterThanOrEqual(StepTrail.monotonicMs(), 0)
    }

    func testNote_SetsTheChargeIdOnlyWhenNoneIsHeld_FromANonEmptyValue() {
        let trail = StepTrail(PaymentAttempt(widget: .standalone3ds, id: "id_1"))

        SdkTelemetry.noteStepCharge3dsId(nil, on: trail)
        SdkTelemetry.noteStepCharge3dsId("", on: trail)
        XCTAssertNil(trail.charge3dsId)
        SdkTelemetry.noteStepCharge3dsId("id_a", on: trail)
        SdkTelemetry.noteStepCharge3dsId("id_b", on: trail)

        XCTAssertEqual(trail.charge3dsId, "id_a")
        XCTAssertEqual(telemetry.events, [], "noting reports nothing")
    }

    func testTerminalSteps_CarryTheirIndex_AndOtherStepsNone() {
        let trail = StepTrail(PaymentAttempt(widget: .standalone3ds, id: "id_1"))

        SdkTelemetry.step(trail, .challengeStarted, TelemetryEvent.StepFields(terminalIndex: 9), telemetry: telemetry)
        SdkTelemetry.step(trail, .authSuccess, terminal: true, TelemetryEvent.StepFields(status3ds: "success"),
                          telemetry: telemetry)
        SdkTelemetry.step(trail, .chargeError, terminal: true, telemetry: telemetry)

        XCTAssertEqual(telemetry.steps.map(\.fields.terminalIndex), [nil, 1, 2])
        XCTAssertEqual(telemetry.steps.map(\.fields.status3ds), [nil, "success", nil])
    }

    func testTheTrail_StillReports_AfterTheAttemptFinished() throws {
        var attempt = SdkTelemetry.startPayment(.payPal, telemetry: telemetry)
        let paymentId = try XCTUnwrap(attempt?.id)
        let trail = SdkTelemetry.startSteps(attempt)
        SdkTelemetry.step(trail, .captureStarted, telemetry: telemetry)

        SdkTelemetry.finishPayment(&attempt, .success, telemetry: telemetry)
        XCTAssertNil(attempt)
        SdkTelemetry.step(trail, .widgetRemoved, telemetry: telemetry)

        XCTAssertEqual(telemetry.steps.map(\.name), [.captureStarted, .widgetRemoved])
        XCTAssertEqual(telemetry.steps.map(\.seq), [1, 2])
        guard case let .paymentStep(widget, stepPaymentId, _) = try XCTUnwrap(telemetry.events.last) else {
            return XCTFail("Expected a step")
        }
        XCTAssertEqual(widget, "PayPalWidget")
        XCTAssertEqual(stepPaymentId, paymentId)
    }

    func testThe41stStep_IsNotReported_TerminalOrNot() {
        let trail = StepTrail(PaymentAttempt(widget: .cardDetails, id: "id_1"))
        for _ in 0..<StepTrail.maxSteps {
            SdkTelemetry.step(trail, .appBackgrounded, telemetry: telemetry)
        }
        XCTAssertEqual(StepTrail.maxSteps, 40)
        XCTAssertEqual(telemetry.steps.map(\.seq), Array(1...40))

        SdkTelemetry.step(trail, .appForegrounded, telemetry: telemetry)
        SdkTelemetry.step(trail, .widgetFailed, terminal: true, telemetry: telemetry)
        SdkTelemetry.stepFailed(trail, SilentFailure.afterpayNoPresenter, terminal: true, telemetry: telemetry)

        XCTAssertEqual(telemetry.steps.count, 40)
    }

    func testForeground_CarriesTheTimeAway_OnlyRightAfterABackground() {
        let trail = StepTrail(PaymentAttempt(widget: .standalone3ds, id: "id_1"), uptime: { self.uptime })

        SdkTelemetry.appForegrounded(trail, open: true, telemetry: telemetry)
        uptime += 100
        SdkTelemetry.appBackgrounded(trail, open: true, telemetry: telemetry)
        uptime += 4_200
        SdkTelemetry.appForegrounded(trail, open: true, telemetry: telemetry)
        SdkTelemetry.appForegrounded(trail, open: true, telemetry: telemetry)

        XCTAssertEqual(telemetry.steps, [
            .init(name: .appForegrounded, seq: 1, fields: TelemetryEvent.StepFields()),
            .init(name: .appBackgrounded, seq: 2, fields: TelemetryEvent.StepFields()),
            .init(name: .appForegrounded, seq: 3, fields: TelemetryEvent.StepFields(durationMs: 4_200)),
            .init(name: .appForegrounded, seq: 4, fields: TelemetryEvent.StepFields())
        ])
    }

    func testBackgroundAndForeground_GiveNothing_WhenNotOpenOrAfterATerminalStep() {
        let trail = StepTrail(PaymentAttempt(widget: .standalone3ds, id: "id_1"), uptime: { self.uptime })

        SdkTelemetry.appBackgrounded(nil, open: true, telemetry: telemetry)
        SdkTelemetry.appForegrounded(nil, open: true, telemetry: telemetry)
        SdkTelemetry.appBackgrounded(trail, open: false, telemetry: telemetry)
        uptime += 300
        SdkTelemetry.appForegrounded(trail, open: false, telemetry: telemetry)
        SdkTelemetry.appForegrounded(trail, open: true, telemetry: telemetry)
        SdkTelemetry.appBackgrounded(trail, open: true, telemetry: telemetry)
        SdkTelemetry.step(trail, .authSuccess, terminal: true, telemetry: telemetry)
        SdkTelemetry.appForegrounded(trail, open: true, telemetry: telemetry)
        SdkTelemetry.appBackgrounded(trail, open: true, telemetry: telemetry)

        XCTAssertEqual(telemetry.steps.map(\.name), [.appForegrounded, .appBackgrounded, .authSuccess])
        XCTAssertEqual(telemetry.steps.map(\.fields.durationMs), [nil, nil, nil])
    }

    func testBackgroundAndForeground_CountAgainstTheStepLimit() {
        let trail = StepTrail(PaymentAttempt(widget: .standalone3ds, id: "id_1"))

        for _ in 0..<StepTrail.maxSteps {
            SdkTelemetry.appBackgrounded(trail, open: true, telemetry: telemetry)
            SdkTelemetry.appForegrounded(trail, open: true, telemetry: telemetry)
        }

        XCTAssertEqual(telemetry.steps.count, StepTrail.maxSteps)
    }

    func testConcurrentStepsAndNotes_GiveEachSequenceNumberOnce() {
        let trail = StepTrail(PaymentAttempt(widget: .standalone3ds, id: "id_1"))
        let telemetry = self.telemetry

        DispatchQueue.concurrentPerform(iterations: 60) { index in
            SdkTelemetry.noteStepCharge3dsId("id_\(index)", on: trail)
            SdkTelemetry.step(trail, .appBackgrounded, terminal: index.isMultiple(of: 2), telemetry: telemetry)
        }

        XCTAssertEqual(telemetry.steps.map(\.seq).sorted(), Array(1...StepTrail.maxSteps))
        XCTAssertEqual(telemetry.steps.compactMap(\.fields.terminalIndex).sorted(),
                       Array(1...telemetry.steps.filter { $0.fields.terminalIndex != nil }.count))
        XCTAssertEqual(trail.charge3dsId?.hasPrefix("id_"), true)
    }

    func testStepFailed_CarriesTheErrorsCode_AndTheAPIStatusAndCodeWhenGiven_NeverAMessage() {
        let trail = StepTrail(PaymentAttempt(widget: .cardDetails, id: "id_1"))

        SdkTelemetry.stepFailed(trail, SilentFailure.afterpayNoPresenter, telemetry: telemetry)
        let tokenising = CardDetailsError.errorTokenisingCard(error: Self.errorRes)
        SdkTelemetry.stepFailed(trail, tokenising, api: Self.errorRes, terminal: true, telemetry: telemetry)
        SdkTelemetry.stepFailed(trail, NSError(domain: "SampleDomain", code: 1), telemetry: telemetry)

        XCTAssertEqual(telemetry.steps, [
            .init(name: .widgetFailed, seq: 1, fields: TelemetryEvent.StepFields(errorCode: "AFTERPAY_NO_PRESENTER")),
            .init(name: .widgetFailed, seq: 2,
                  fields: TelemetryEvent.StepFields(errorCode: tokenising.code, apiStatus: 400, apiErrorCode: "declined",
                                                    terminalIndex: 1)),
            .init(name: .widgetFailed, seq: 3, fields: TelemetryEvent.StepFields())
        ])
        XCTAssertFalse(tokenising.code.isEmpty)
        XCTAssertFalse(String(describing: telemetry.events).contains("Declined"))
    }

    private func fields(_ ran: () -> Void) -> TelemetryEvent.StepFields {
        ran()
        return TelemetryEvent.StepFields()
    }

    func testStepFailed_GivesAStandalone3DSWebViewErrorItsTransportKind() {
        let trail = StepTrail(PaymentAttempt(widget: .standalone3ds, id: "id_1"))
        let errors = [
            (NSURLErrorDomain, NSURLErrorTimedOut), (NSURLErrorDomain, NSURLErrorServerCertificateUntrusted),
            (NSURLErrorDomain, NSURLErrorCannotFindHost), (NSURLErrorDomain, NSURLErrorBadURL), ("WKErrorDomain", 2),
            ("SampleDomain", NSURLErrorTimedOut)
        ]

        for (domain, code) in errors {
            let failure = Standalone3DSError.webViewFailed(error: NSError(domain: domain, code: code))
            SdkTelemetry.stepFailed(trail, failure, telemetry: telemetry)
        }
        SdkTelemetry.stepFailed(trail, Standalone3DSError.mappingFailed, telemetry: telemetry)
        SdkTelemetry.stepFailed(trail, NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut), telemetry: telemetry)

        XCTAssertEqual(telemetry.steps.map(\.fields.errorType),
                       [.timeout, .tls, .connection, .unknown, .unknown, .unknown, nil, nil])
        XCTAssertEqual(telemetry.steps.compactMap(\.fields.serverAddress), [])
        XCTAssertEqual(telemetry.steps.compactMap(\.fields.inBackground), [])
    }

    func testStepFailed_GivesAStandalone3DSWebViewErrorOnlyAWebOrNativeHost() {
        let trail = StepTrail(PaymentAttempt(widget: .standalone3ds, id: "id_1"))
        let urls = [
            "https://name:word@acs.example.com:8443/path?session=xyzzy", "HTTP://acs.example.com", "bankapp://reference-1/return",
            "https://a%2Fb.example.com/", "about:blank"
        ]

        for url in urls {
            let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut,
                                userInfo: [NSURLErrorFailingURLErrorKey: URL(string: url) as Any])
            SdkTelemetry.stepFailed(trail, Standalone3DSError.webViewFailed(error: error), telemetry: telemetry)
        }
        for host in ["widget.example.com", "widget.example.com/path?session=xyzzy", "widget.example.com\n"] {
            let error = NSError(domain: Standalone3DSError.errorDomain, code: 1,
                                userInfo: [Standalone3DSError.ContextKey.failingHost: host])
            SdkTelemetry.stepFailed(trail, Standalone3DSError.webViewFailed(error: error), telemetry: telemetry)
        }

        XCTAssertEqual(telemetry.steps.map(\.fields.serverAddress),
                       ["acs.example.com", "acs.example.com", nil, nil, nil, "widget.example.com", nil, nil])
    }
}
