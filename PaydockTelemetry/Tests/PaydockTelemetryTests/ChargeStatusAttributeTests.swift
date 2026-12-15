//
//  ChargeStatusAttributeTests.swift
//  PaydockTelemetryTests
//
//  Copyright © 2026 Paydock Ltd. All rights reserved.

import Foundation
import PaydockTelemetry
import XCTest

/// § 5.9 (MD-122): the `unconfirmed` outcome and the charge status on the finish, only among its four values, only for
/// the `success` and `unconfirmed` outcomes, right after the duration, and kept by the reducer on the finish it rebuilds.
final class ChargeStatusAttributeTests: XCTestCase {

    private typealias Samples = SensitiveSamples
    private typealias ChargeStatus = TelemetryEvent.ChargeStatus

    private static let paymentId = "7e4b1c92-3a5d-4f08-b6e1-9d2c8a0f5b47"
    private static let widget = "PayPalWidget"
    private static let key = "paydock.charge.status"

    // MARK: - Parser

    func testTheFourStatuses_AreTheWireNames_AndParse() {
        XCTAssertEqual(ChargeStatus.allCases.map(\.rawValue), ["complete", "pending", "inreview", "wallet_initialized"])
        XCTAssertEqual(ChargeStatus.parse("complete"), .complete)
        XCTAssertEqual(ChargeStatus.parse("pending"), .pending)
        XCTAssertEqual(ChargeStatus.parse("inreview"), .inreview)
        XCTAssertEqual(ChargeStatus.parse("wallet_initialized"), .walletInitialized)
    }

    func testAnyOtherStatus_OrNone_ParsesToNil() {
        for status in ["failed", "declined", "COMPLETE", "complete ", "in_review", "walletInitialized", ""] {
            XCTAssertNil(ChargeStatus.parse(status), status)
        }
        XCTAssertNil(ChargeStatus.parse(nil))
    }

    // MARK: - Finished

    func testFinished_ASuccessOrAnUnconfirmed_CarriesEachStatus() {
        for outcome in [TelemetryEvent.PaymentOutcome.success, .unconfirmed] {
            for status in ChargeStatus.allCases {
                let record = Self.record(Self.finished(outcome, status))

                XCTAssertEqual(record.value(Self.key), .string(status.rawValue), "\(outcome.rawValue) \(status.rawValue)")
                XCTAssertEqual(record.attributes.last?.key, Self.key)
                XCTAssertEqual(Allowlist.filter(record), record)
                XCTAssertEqual(Allowlist.violations(resource: Self.resource(), records: [record]), [], status.rawValue)
            }
        }
    }

    func testFinished_EveryOtherOutcome_HasNoStatus() {
        let others = TelemetryEvent.PaymentOutcome.allCases.filter { $0 != .success && $0 != .unconfirmed }

        XCTAssertEqual(others, [.declined, .error, .cancelled])
        for outcome in others {
            for status in ChargeStatus.allCases {
                XCTAssertNil(Self.record(Self.finished(outcome, status)).value(Self.key), "\(outcome.rawValue) \(status.rawValue)")
            }
        }
    }

    func testFinished_WithoutAStatus_HasNoKey() {
        for outcome in TelemetryEvent.PaymentOutcome.allCases {
            XCTAssertNil(Self.record(Self.finished(outcome, nil)).value(Self.key), outcome.rawValue)
        }
    }

    func testTheStatus_ComesRightAfterTheDuration_AndBeforeTheThreeDSKeys() {
        let record = Self.record(.paymentFinished(widget: Self.widget, paymentId: Self.paymentId, outcome: .unconfirmed,
                                                  durationMs: 24_310, charge3dsId: "6741b9c2e4a17f0d3c5b8a9e",
                                                  flow: .challenge, chargeStatus: .inreview))

        XCTAssertEqual(record.attributes.map(\.key), [
            "event.name", "session.id", "log.record.uid", "network.connection.type", "paydock.widget",
            "paydock.payment.id", "paydock.payment.outcome", "paydock.payment.duration_ms", "paydock.charge.status",
            "paydock.3ds.charge_id", "paydock.3ds.flow"
        ])
    }

    func testAnUnconfirmed_CarriesNoErrorCode_AndTheBodyStaysWidgetOutcome() {
        let record = Self.record(.paymentFinished(widget: Self.widget, paymentId: Self.paymentId, outcome: .unconfirmed,
                                                  errorCode: "PAYPAL_UNKNOWN", durationMs: 24_310,
                                                  chargeStatus: .walletInitialized))

        XCTAssertNil(record.value("paydock.error.code"))
        XCTAssertEqual(record.value("paydock.payment.outcome"), .string("unconfirmed"))
        XCTAssertEqual(record.value(Self.key), .string("wallet_initialized"))
        XCTAssertEqual(record.severity, .info)
        XCTAssertEqual(record.body, "paydock.payment.finished · PayPalWidget · unconfirmed")
    }

    // MARK: - Allowlist

    func testTheKey_IsAStringRightAfterTheDuration_AndBeforeTheThreeDSKeys() throws {
        let index = try XCTUnwrap(Allowlist.recordKeys.firstIndex(of: Self.key))

        XCTAssertEqual(Allowlist.recordKeys[index - 1], "paydock.payment.duration_ms")
        XCTAssertEqual(Allowlist.recordKeys[index + 1], "paydock.3ds.charge_id")
        XCTAssertEqual(Allowlist.recordKinds[Self.key], .string)
    }

    func testAnUnlistedStatus_IsRejected() {
        let base = Self.record(Self.finished(.success, .complete))
        for status in ["failed", "COMPLETE", "complete ", "in_review", ""] {
            let record = base.with(Self.key, .string(status))

            XCTAssertFalse(Allowlist.violations(resource: Self.resource(), records: [record]).isEmpty, status)
            XCTAssertNil(Allowlist.filter(record).value(Self.key), status)
        }
        XCTAssertNil(Allowlist.filter(base.with(Self.key, .int(1))).value(Self.key))
    }

    func testAnUnconfirmedOutcome_IsKept() {
        let record = Self.record(Self.finished(.unconfirmed, nil))

        XCTAssertEqual(Allowlist.filter(record), record)
        XCTAssertEqual(Allowlist.violations(resource: Self.resource(), records: [record]), [])
    }

    // MARK: - Reducer

    func testTheReducer_KeepsTheOutcomeAndTheStatus_OnTheFinishItRebuilds() {
        let sequence = RecordSequence()
        let initial = TelemetryState(enabled: true, sessionId: "session")
        let started = TelemetryReducer.reduce(
            initial,
            .reported(.paymentStarted(widget: Self.widget, paymentId: Self.paymentId), now: 1_000, elapsed: 1_000),
            now: 1_000, elapsed: 1_000, sequence: sequence
        )
        let finished = TelemetryReducer.reduce(
            started.state,
            .reported(.paymentFinished(widget: Self.widget, paymentId: Self.paymentId, outcome: .unconfirmed, durationMs: 5,
                                       chargeStatus: .inreview),
                      now: 2_000, elapsed: 25_310),
            now: 2_000, elapsed: 25_310, sequence: sequence
        )

        guard case let .persist(record) = finished.effects.first else {
            return XCTFail("the finish persists a record")
        }
        XCTAssertEqual(record.event, .paymentFinished(widget: Self.widget, paymentId: Self.paymentId, outcome: .unconfirmed,
                                                      durationMs: 24_310, chargeStatus: .inreview))
    }

    // MARK: - Helpers

    private static func finished(_ outcome: TelemetryEvent.PaymentOutcome, _ status: ChargeStatus?) -> TelemetryEvent {
        .paymentFinished(widget: widget, paymentId: paymentId, outcome: outcome, durationMs: 24_310, chargeStatus: status)
    }

    private static func record(_ event: TelemetryEvent) -> TelemetryRecord {
        let pending = PendingRecord(id: "\(Samples.sessionId)-4", sessionId: Samples.sessionId, event: event,
                                    createdAt: Samples.builtAt)
        return RecordFactory.create(pending, connection: .wifi)
    }

    private static func resource() -> ResourceAttributes {
        ResourceAttributes(serviceVersion: "4.9.1", deploymentEnvironmentName: "sandbox", osVersion: "18.1",
                           deviceModelIdentifier: "iPhone15,2", appInstallationId: "5f0d2b8a-6c41-4e97-a3b2-8d1e7c9f4a60",
                           appId: "com.paydock.example", appVersion: "1.0.0", appDebuggable: true)
    }
}
