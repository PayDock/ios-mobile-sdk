//
//  SdkTelemetry+Steps.swift
//  MobileSDK
//
//  Copyright © 2026 Paydock Ltd.

import Foundation
import NetworkingLib
import PaydockTelemetry

extension SdkTelemetry {
    static func startSteps(_ attempt: PaymentAttempt?) -> StepTrail? {
        attempt.map { StepTrail($0) }
    }

    static func noteStepCharge3dsId(_ charge3dsId: String?, on trail: StepTrail?) {
        trail?.noteCharge3dsId(charge3dsId)
    }

    static func step(_ trail: StepTrail?, _ name: TelemetryEvent.StepName, terminal: Bool = false,
                     _ fields: @autoclosure () -> TelemetryEvent.StepFields = .init(),
                     telemetry: any Telemetry = TelemetryBinding.current) {
        guard let trail, telemetry.isActive, let step = trail.next(name, terminal: terminal, fields) else {
            return
        }
        telemetry.report(.paymentStep(widget: trail.widget.rawValue, paymentId: trail.paymentId, step: step))
    }

    static func stepFailed(_ trail: StepTrail?, _ error: any Error, api: ErrorRes? = nil, terminal: Bool = false,
                           telemetry: any Telemetry = TelemetryBinding.current) {
        let threeDS = error as? Standalone3DSError
        step(trail, .widgetFailed, terminal: terminal,
             TelemetryEvent.StepFields(errorCode: SdkErrorFacts.code(error), serverAddress: failingHost(threeDS),
                                       errorType: transportKind(threeDS), apiStatus: api?.status,
                                       apiErrorCode: api?.error?.code, inBackground: threeDS?.inBackground),
             telemetry: telemetry)
    }

    static func appBackgrounded(_ trail: StepTrail?, open: Bool, telemetry: any Telemetry = TelemetryBinding.current) {
        guard let trail, open, !trail.hasTerminal, !trail.isRemoved else {
            return
        }
        trail.noteBackground()
        step(trail, .appBackgrounded, telemetry: telemetry)
    }

    static func appForegrounded(_ trail: StepTrail?, open: Bool, telemetry: any Telemetry = TelemetryBinding.current) {
        guard let trail, open, !trail.hasTerminal, !trail.isRemoved else {
            return
        }
        let away = trail.takeBackgroundMs()
        step(trail, .appForegrounded, .init(durationMs: away), telemetry: telemetry)
    }

    private static func failingHost(_ error: Standalone3DSError?) -> String? {
        guard case let .webViewFailed(nsError) = error, let host = error?.failingHost,
              host.range(of: "^[A-Za-z0-9.-]{1,64}\\z", options: .regularExpression) != nil else {
            return nil
        }
        let scheme = (nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.scheme?.lowercased()
        let isNative = nsError.userInfo[Standalone3DSError.ContextKey.failingHost] is String
        return isNative || scheme == "http" || scheme == "https" ? host : nil
    }

    private static func transportKind(_ error: Standalone3DSError?) -> TelemetryEvent.TransportKind? {
        guard case let .webViewFailed(nsError) = error else {
            return nil
        }
        guard nsError.domain == NSURLErrorDomain else {
            return .unknown
        }
        return NetworkFailureFacts.transportKind(URLError.Code(rawValue: nsError.code))
    }
}
