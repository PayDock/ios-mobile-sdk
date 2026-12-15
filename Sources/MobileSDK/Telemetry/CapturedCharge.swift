//
//  CapturedCharge.swift
//  MobileSDK
//
//  Copyright © 2026 Paydock Ltd.

import PaydockTelemetry

/// § 5.9 (MD-122): how a capture call that answered 2xx finishes its attempt, by the charge status in its response.
enum CapturedCharge {
    typealias Finish = (outcome: TelemetryEvent.PaymentOutcome, chargeStatus: TelemetryEvent.ChargeStatus?)

    /// `complete` and `pending`: success with the status. `inreview` and `wallet_initialized`: unconfirmed with the
    /// status. Any other status, or none: success with no status, never the raw text.
    static func finish(status: String?) -> Finish {
        let chargeStatus = TelemetryEvent.ChargeStatus.parse(status)
        switch chargeStatus {
        case .inreview, .walletInitialized:
            return (.unconfirmed, chargeStatus)
        case .complete, .pending, nil:
            return (.success, chargeStatus)
        }
    }
}
