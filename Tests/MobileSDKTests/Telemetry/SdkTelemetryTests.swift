//
//  SdkTelemetryTests.swift
//  MobileSDK
//
//  Copyright © 2026 Paydock Ltd.

import Foundation
import XCTest
@testable import MobileSDK
@testable import NetworkingLib
import PaydockTelemetry

final class SdkTelemetryTests: XCTestCase {

    private static let errorRes = ErrorRes(status: 400, error: .init(message: "Declined", code: "declined", details: nil),
                                           resource: nil, errorSummary: nil)

    private let telemetry = RecordingTelemetry()

    override func setUp() {
        super.setUp()
        TelemetryBinding.bind(TelemetrySelection(telemetry: NoOpTelemetry(), runtime: NoOpTelemetry()))
    }

    override func tearDown() {
        TelemetryBinding.bind(TelemetrySelection(telemetry: NoOpTelemetry(), runtime: NoOpTelemetry()))
        super.tearDown()
    }

    // MARK: - reportSdkError

    func testReportSdkError_ReportsOnce_WithItsCodeWidgetKindAndASite() throws {
        SdkTelemetry.reportSdkError(SilentFailure.afterpayNoPresenter, widget: .afterpay, telemetry: telemetry)

        let report = try XCTUnwrap(telemetry.reports.first)
        XCTAssertEqual(telemetry.reports.count, 1)
        XCTAssertEqual(report.event, .sdkError(
            error: TelemetryEvent.ErrorInfo(type: "MobileSDK.SilentFailure", frames: []),
            errorCode: "AFTERPAY_NO_PRESENTER",
            widget: "AfterpayWidget"
        ))
        let site = try XCTUnwrap(report.site)
        XCTAssertFalse(site.returnAddresses.isEmpty)
        XCTAssertLessThanOrEqual(site.returnAddresses.count, TelemetryEvent.ErrorInfo.maxFrames)
        XCTAssertEqual(site.threadName, "main")
    }

    func testReportSdkError_AWidgetErrorWithACause_ReportsItsCauseChain() throws {
        let failure = ZipError.webViewFailed(error: NSError(domain: "WebKitErrorDomain", code: 102))

        SdkTelemetry.reportSdkError(failure, widget: .zip, telemetry: telemetry)

        guard case let .sdkError(error, errorCode, widget, apiError, _) = try XCTUnwrap(telemetry.events.first) else {
            return XCTFail("Expected an SDK error")
        }
        XCTAssertEqual(error.type, "MobileSDK.ZipError")
        XCTAssertEqual(error.causeTypes, ["NSError WebKitErrorDomain 102"])
        XCTAssertEqual(errorCode, "ZIP_WEBVIEW_FAILED")
        XCTAssertEqual(widget, "ZipWidget")
        XCTAssertNil(apiError)
    }

    func testReportSdkError_NoWidget_ReportsWithoutOne() {
        SdkTelemetry.reportSdkError(PayPalDataCollectorError.parsingError, widget: nil, telemetry: telemetry)

        XCTAssertEqual(telemetry.events, [.sdkError(
            error: TelemetryEvent.ErrorInfo(type: "MobileSDK.PayPalDataCollectorError", frames: []),
            errorCode: "PAYPAL_DATA_COLLECTOR_PARSING_ERROR"
        )])
    }

    /// The request rule (MD-39): a request error, a widget error wrapping one and a widget error holding an error body
    /// send nothing.
    func testReportSdkError_RequestCaused_SendsNothing() {
        let errors: [any Error] = [
            RequestError.noResponse,
            RequestError.connectionError(URLError(.timedOut)),
            RequestError.requestError(Self.errorRes),
            CardDetailsError.unknownError(.connectionError(URLError(.notConnectedToInternet))),
            AfterpayError.unknownError(.decode(nil)),
            CardDetailsError.errorTokenisingCard(error: Self.errorRes),
            PayPalVaultError.createSetupToken(error: Self.errorRes),
            PayPalDataCollectorError.initialisationClientId(error: Self.errorRes)
        ]

        for error in errors {
            SdkTelemetry.reportSdkError(error, widget: .cardDetails, telemetry: telemetry)
        }

        XCTAssertEqual(telemetry.reports, [])
    }

    func testReportSdkError_OutcomesAndACancellation_SendNothing() {
        let errors: [any Error] = [
            AfterpayError.transactionCanceled,
            ApplePayError.userCanceledPayment,
            PayPalError.userCancelled,
            PayPalVaultError.userCancelled,
            ZipError.transactionCanceled(checkoutId: nil),
            ZipError.transactionDeclined(checkoutId: nil),
            ZipError.transactionReferred(checkoutId: nil),
            CancellationError()
        ]

        for error in errors {
            SdkTelemetry.reportSdkError(error, widget: .zip, telemetry: telemetry)
        }

        XCTAssertEqual(telemetry.reports, [])
    }

    func testReportSdkError_AnUnknownErrorWithoutARequestError_IsReported() {
        SdkTelemetry.reportSdkError(CardDetailsError.unknownError(nil), widget: .cardDetails, telemetry: telemetry)

        XCTAssertEqual(telemetry.events.count, 1)
    }

    // MARK: - Inactive

    func testInactive_ReceivesNothing() {
        let inactive = RecordingTelemetry(isActive: false)

        SdkTelemetry.reportSdkError(SilentFailure.cardExpiryUnreadable, widget: .cardDetails, telemetry: inactive)
        SdkTelemetry.reportUncaught(SampleSwiftError(), widget: .cardDetails, telemetry: inactive)
        SdkTelemetry.reportWidgetOpened(.cardDetails, telemetry: inactive)

        XCTAssertEqual(inactive.reports, [])
    }

    // MARK: - reportUncaught

    func testReportUncaught_ReportsAnUncaughtException_WithItsWidgetAndASite() throws {
        SdkTelemetry.reportUncaught(SampleSwiftError(), widget: .giftCard, telemetry: telemetry)

        let report = try XCTUnwrap(telemetry.reports.first)
        XCTAssertEqual(telemetry.reports.count, 1)
        XCTAssertEqual(report.event, .uncaughtException(
            error: TelemetryEvent.ErrorInfo(type: "MobileSDKTests.SampleSwiftError", frames: []),
            widget: "GiftCardWidget"
        ))
        XCTAssertFalse(try XCTUnwrap(report.site).returnAddresses.isEmpty)
    }

    func testReportUncaught_ARequestError_IsReported() {
        SdkTelemetry.reportUncaught(RequestError.noResponse, widget: nil, telemetry: telemetry)

        XCTAssertEqual(telemetry.events, [.uncaughtException(
            error: TelemetryEvent.ErrorInfo(type: "NetworkingLib.RequestError.noResponse", frames: [])
        )])
    }

    func testReportUncaught_ACancellation_SendsNothing() {
        SdkTelemetry.reportUncaught(CancellationError(), widget: .giftCard, telemetry: telemetry)

        XCTAssertEqual(telemetry.reports, [])
    }

    // MARK: - reportWidgetOpened

    func testReportWidgetOpened_ReportsTheName_WithoutASite() {
        SdkTelemetry.reportWidgetOpened(.mpgs3ds, telemetry: telemetry)

        XCTAssertEqual(telemetry.reports, [RecordingTelemetry.Report(event: .widgetOpened(widget: "MPGS3dsWidget"), site: nil)])
    }

    // MARK: - Payment attempts (D24)

    func testStartPayment_Inactive_IsNil_AndReportsNothing() {
        let inactive = RecordingTelemetry(isActive: false)

        var attempt = SdkTelemetry.startPayment(.cardDetails, telemetry: inactive)
        SdkTelemetry.finishPayment(&attempt, .success, telemetry: inactive)
        SdkTelemetry.recordFailedPayment(.mpgs3ds, error: MPGS3dsError.invalidToken, once: (ReportOnce(), "token"),
                                         telemetry: inactive)

        XCTAssertNil(attempt)
        XCTAssertEqual(inactive.reports, [])
    }

    func testStartPayment_ReportsAStart_WithANewLowercaseUuid_AndNoSite() throws {
        let attempt = try XCTUnwrap(SdkTelemetry.startPayment(.payPal, telemetry: telemetry))
        let second = try XCTUnwrap(SdkTelemetry.startPayment(.payPal, telemetry: telemetry))

        XCTAssertEqual(attempt.widget, .payPal)
        XCTAssertNotNil(UUID(uuidString: attempt.id))
        XCTAssertEqual(attempt.id, attempt.id.lowercased())
        XCTAssertNotEqual(attempt.id, second.id)
        XCTAssertEqual(telemetry.reports.first,
                       RecordingTelemetry.Report(event: .paymentStarted(widget: "PayPalWidget", paymentId: attempt.id),
                                                 site: nil))
    }

    func testFinishPayment_Twice_ReportsOnce_AndClearsTheAttempt() throws {
        var attempt = SdkTelemetry.startPayment(.applePay, telemetry: telemetry)
        let id = try XCTUnwrap(attempt?.id)

        SdkTelemetry.finishPayment(&attempt, .success, telemetry: telemetry)
        SdkTelemetry.finishPayment(&attempt, .cancelled, telemetry: telemetry)

        XCTAssertNil(attempt)
        XCTAssertEqual(telemetry.events, [
            .paymentStarted(widget: "ApplePayWidget", paymentId: id),
            .paymentFinished(widget: "ApplePayWidget", paymentId: id, outcome: .success)
        ])
    }

    func testFinishPayment_ANilAttempt_ReportsNothing() {
        var attempt: PaymentAttempt?

        SdkTelemetry.finishPayment(&attempt, .failed(SilentFailure.cardExpiryUnreadable), telemetry: telemetry)

        XCTAssertEqual(telemetry.reports, [])
    }

    func testFinishPayment_EachEnd_ReportsItsOutcome() {
        let ends: [(PaymentEnd, TelemetryEvent.PaymentOutcome)] = [
            (.success, .success), (.declined, .declined), (.cancelled, .cancelled), (.failed(SampleSwiftError()), .error)
        ]

        for (end, _) in ends {
            var attempt = SdkTelemetry.startPayment(.mpgs3ds, telemetry: telemetry)
            SdkTelemetry.finishPayment(&attempt, end, telemetry: telemetry)
        }

        XCTAssertEqual(telemetry.payments, ends.flatMap { [.started(.mpgs3ds), .finished(.mpgs3ds, $0.1, nil)] })
        XCTAssertTrue(telemetry.paymentsArePaired)
    }

    func testFinishPayment_Failed_CarriesTheErrorsCode_AndAnErrorWithoutOneNone() {
        let errors: [any Error] = [
            CardDetailsError.errorTokenisingCard(error: Self.errorRes),
            CardDetailsError.unknownError(.connectionError(URLError(.timedOut))),
            SilentFailure.cardExpiryUnreadable,
            PayPalError.userCancelled,
            SampleSwiftError()
        ]

        for error in errors {
            var attempt = SdkTelemetry.startPayment(.cardDetails, telemetry: telemetry)
            SdkTelemetry.finishPayment(&attempt, .failed(error), telemetry: telemetry)
        }

        XCTAssertEqual(telemetry.payments.filter { if case .finished = $0 { return true } else { return false } }, [
            .finished(.cardDetails, .error, "CARD_TOKENISE_ERROR"),
            .finished(.cardDetails, .error, "CARD_NETWORK"),
            .finished(.cardDetails, .error, "CARD_EXPIRY_UNREADABLE"),
            .finished(.cardDetails, .error, "PAYPAL_USER_CANCELED"),
            .finished(.cardDetails, .error, nil)
        ])
        XCTAssertEqual(telemetry.sdkErrors, [], "a finish is not an SDK error")
    }

    func testFinishPayment_FailedWithCode_CarriesItsCode() {
        var attempt = SdkTelemetry.startPayment(.standalone3ds, telemetry: telemetry)

        SdkTelemetry.finishPayment(&attempt, .failedWithCode("CHARGE_ERROR"), telemetry: telemetry)

        XCTAssertNil(attempt)
        XCTAssertEqual(telemetry.payments, [
            .started(.standalone3ds), .finished(.standalone3ds, .error, "CHARGE_ERROR")
        ])
        XCTAssertTrue(telemetry.paymentsArePaired)
        XCTAssertEqual(telemetry.sdkErrors, [], "a finish is not an SDK error")
    }

    func testFinishPayment_TurnedInactiveAfterTheStart_ClearsTheAttempt_AndReportsNothing() {
        var attempt = SdkTelemetry.startPayment(.payPal, telemetry: telemetry)
        let inactive = RecordingTelemetry(isActive: false)

        SdkTelemetry.finishPayment(&attempt, .success, telemetry: inactive)

        XCTAssertNil(attempt)
        XCTAssertEqual(inactive.reports, [])
    }

    func testRecordFailedPayment_ReportsAStartAndAnErrorFinish_OncePerKey() {
        let memory = ReportOnce()

        SdkTelemetry.recordFailedPayment(.standalone3ds, error: Standalone3DSError.invalidToken, once: (memory, "a"),
                                         telemetry: telemetry)
        SdkTelemetry.recordFailedPayment(.standalone3ds, error: Standalone3DSError.invalidToken, once: (memory, "a"),
                                         telemetry: telemetry)
        SdkTelemetry.recordFailedPayment(.standalone3ds, error: Standalone3DSError.invalidToken, once: (memory, "b"),
                                         telemetry: telemetry)

        XCTAssertEqual(telemetry.payments, [
            .started(.standalone3ds), .finished(.standalone3ds, .error, "STANDALONE_3DS_INVALID_TOKEN"),
            .started(.standalone3ds), .finished(.standalone3ds, .error, "STANDALONE_3DS_INVALID_TOKEN")
        ])
        XCTAssertTrue(telemetry.paymentsArePaired)
    }

    func testRecordFailedPayment_Inactive_ClaimsNothing() {
        let memory = ReportOnce()

        SdkTelemetry.recordFailedPayment(.mpgs3ds, error: MPGS3dsError.invalidToken, once: (memory, "key"),
                                         telemetry: RecordingTelemetry(isActive: false))
        SdkTelemetry.recordFailedPayment(.mpgs3ds, error: MPGS3dsError.invalidToken, once: (memory, "key"),
                                         telemetry: telemetry)

        XCTAssertEqual(telemetry.payments, [.started(.mpgs3ds), .finished(.mpgs3ds, .error, "MPGS_3DS_INVALID_TOKEN")])
    }

    func testRecordFailedPayment_WithStep_ReportsOneTerminalWidgetFailed_BetweenTheStartAndTheFinish_OncePerKey() throws {
        let memory = ReportOnce()

        SdkTelemetry.recordFailedPayment(.standalone3ds, error: Standalone3DSError.invalidToken, once: (memory, "a"),
                                         step: true, telemetry: telemetry)
        SdkTelemetry.recordFailedPayment(.standalone3ds, error: Standalone3DSError.invalidToken, once: (memory, "a"),
                                         step: true, telemetry: telemetry)

        let paymentId = try XCTUnwrap(telemetry.paymentIds.first)
        XCTAssertEqual(telemetry.events.count, 3)
        XCTAssertEqual(telemetry.events.first, .paymentStarted(widget: "Standalone3DSWidget", paymentId: paymentId, charge3dsId: nil))
        guard case let .paymentStep(widget, stepPaymentId, step) = telemetry.events[1] else {
            return XCTFail("the second record is not a step")
        }
        XCTAssertEqual(widget, "Standalone3DSWidget")
        XCTAssertEqual(stepPaymentId, paymentId)
        XCTAssertEqual(step.name, .widgetFailed)
        XCTAssertEqual(step.seq, 1)
        XCTAssertNil(step.charge3dsId)
        XCTAssertEqual(step.fields, TelemetryEvent.StepFields(errorCode: "STANDALONE_3DS_INVALID_TOKEN", terminalIndex: 1))
        XCTAssertEqual(telemetry.payments, [
            .started(.standalone3ds), .finished(.standalone3ds, .error, "STANDALONE_3DS_INVALID_TOKEN")
        ])
        XCTAssertTrue(telemetry.paymentsArePaired)
        XCTAssertTrue(telemetry.reports.allSatisfy { $0.site == nil })
    }

    func testRecordFailedPayment_WithoutStep_ReportsNoStep() {
        SdkTelemetry.recordFailedPayment(.mpgs3ds, error: MPGS3dsError.invalidToken, once: (ReportOnce(), "key"),
                                         telemetry: telemetry)

        XCTAssertEqual(telemetry.steps, [])
        XCTAssertEqual(telemetry.events.count, 2)
    }

    // MARK: - The bound facade

    func testTheCalls_DefaultToTheBoundFacade() {
        TelemetryBinding.bind(TelemetrySelection(telemetry: telemetry, runtime: NoOpTelemetry()))

        SdkTelemetry.reportSdkError(SilentFailure.clickToPayTokenMissing, widget: .clickToPay)
        SdkTelemetry.reportUncaught(SampleSwiftError(), widget: .clickToPay)
        SdkTelemetry.reportWidgetOpened(.clickToPay)

        XCTAssertEqual(telemetry.reports.count, 3)
    }
}
