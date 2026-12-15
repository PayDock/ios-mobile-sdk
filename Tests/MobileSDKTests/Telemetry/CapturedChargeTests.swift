//
//  CapturedChargeTests.swift
//  MobileSDK
//
//  Copyright © 2026 Paydock Ltd.

import Foundation
import XCTest
@testable import MobileSDK
import PaydockTelemetry

/// § 5.9 (MD-122): the rule from a capture response's charge status to the finish's outcome and status, the `.captured`
/// end that applies it, and that only the PayPal widget passes one.
final class CapturedChargeTests: XCTestCase {

    private static let sources = "Sources/MobileSDK"
    private static let telemetryDirectory = "Sources/MobileSDK/Telemetry/"
    private static let payPal = "Sources/MobileSDK/Views/PayPal/PayPalVM.swift"
    private static let capturedEnd = SourceScan.makeRegex(#"\.captured\("#)

    private let telemetry = RecordingTelemetry()

    // MARK: - Rule

    func testComplete_IsASuccessWithTheStatus() {
        let finish = CapturedCharge.finish(status: "complete")

        XCTAssertEqual(finish.outcome, .success)
        XCTAssertEqual(finish.chargeStatus, .complete)
    }

    func testPending_IsASuccessWithTheStatus() {
        let finish = CapturedCharge.finish(status: "pending")

        XCTAssertEqual(finish.outcome, .success)
        XCTAssertEqual(finish.chargeStatus, .pending)
    }

    func testInreview_IsUnconfirmedWithTheStatus() {
        let finish = CapturedCharge.finish(status: "inreview")

        XCTAssertEqual(finish.outcome, .unconfirmed)
        XCTAssertEqual(finish.chargeStatus, .inreview)
    }

    func testWalletInitialized_IsUnconfirmedWithTheStatus() {
        let finish = CapturedCharge.finish(status: "wallet_initialized")

        XCTAssertEqual(finish.outcome, .unconfirmed)
        XCTAssertEqual(finish.chargeStatus, .walletInitialized)
    }

    func testAnyOtherStatus_IsASuccessWithNoStatus() {
        for status in ["failed", "declined", "refunded", "COMPLETE", "inreview ", "in_review", ""] {
            let finish = CapturedCharge.finish(status: status)

            XCTAssertEqual(finish.outcome, .success, status)
            XCTAssertNil(finish.chargeStatus, status)
        }
    }

    func testAMissingStatus_IsASuccessWithNoStatus() {
        let finish = CapturedCharge.finish(status: nil)

        XCTAssertEqual(finish.outcome, .success)
        XCTAssertNil(finish.chargeStatus)
    }

    // MARK: - Seam

    func testACapturedEnd_OnPayPal_ReportsTheRulesOutcomeAndStatus_AndNoErrorCode() throws {
        let cases: [(status: String?, finish: CapturedCharge.Finish)] = [
            ("complete", (.success, .complete)), ("pending", (.success, .pending)), ("inreview", (.unconfirmed, .inreview)),
            ("wallet_initialized", (.unconfirmed, .walletInitialized)), ("raw_status_text", (.success, nil)),
            (nil, (.success, nil))
        ]

        for (status, finish) in cases {
            let telemetry = RecordingTelemetry()
            var attempt = SdkTelemetry.startPayment(.payPal, telemetry: telemetry)
            let id = try XCTUnwrap(attempt?.id)

            SdkTelemetry.finishPayment(&attempt, .captured(chargeStatus: status), telemetry: telemetry)

            XCTAssertNil(attempt)
            XCTAssertEqual(telemetry.events.last, .paymentFinished(widget: "PayPalWidget", paymentId: id, outcome: finish.outcome,
                                                                   chargeStatus: finish.chargeStatus), status ?? "nil")
            XCTAssertFalse(String(describing: telemetry.events).contains("raw_status_text"))
            XCTAssertEqual(telemetry.sdkErrors, [], "a finish is not an SDK error")
        }
    }

    func testACapturedEnd_OnAnotherWidget_IsASuccessWithNoStatus() {
        var attempt = SdkTelemetry.startPayment(.applePay, telemetry: telemetry)

        SdkTelemetry.finishPayment(&attempt, .captured(chargeStatus: "inreview"), telemetry: telemetry)

        XCTAssertEqual(telemetry.payments, [.started(.applePay), .finished(.applePay, .success, nil)])
        XCTAssertEqual(telemetry.chargeStatuses, [nil])
    }

    func testEveryOtherEnd_OnPayPal_SendsNoStatus() {
        let ends: [PaymentEnd] = [.success, .declined, .cancelled, .failedWithCode("PAYPAL_UNKNOWN"),
                                  .failed(PayPalError.unknownError(nil))]

        for end in ends {
            var attempt = SdkTelemetry.startPayment(.payPal, telemetry: telemetry)
            SdkTelemetry.finishPayment(&attempt, end, telemetry: telemetry)
        }

        XCTAssertEqual(telemetry.chargeStatuses, [nil, nil, nil, nil, nil])
    }

    // MARK: - Source scan

    func testACapturedEnd_IsPassedOnlyByThePayPalWidget() throws {
        let files = try SourceScan.files(under: Self.sources)
        XCTAssertFalse(files.isEmpty, "No .swift file under \(Self.sources): wrong repo root")

        for file in files where !file.path.hasPrefix(Self.telemetryDirectory) {
            XCTAssertEqual(SourceScan.count(Self.capturedEnd, in: file.code), file.path == Self.payPal ? 1 : 0,
                           ".captured( ends in \(file.path)")
        }
        XCTAssertTrue(files.contains { $0.path == Self.payPal }, "\(Self.payPal) is missing")
    }
}
