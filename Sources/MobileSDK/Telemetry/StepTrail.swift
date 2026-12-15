//
//  StepTrail.swift
//  MobileSDK
//
//  Copyright © 2026 Paydock Ltd.

import Foundation
import PaydockTelemetry

/// The steps of one payment attempt; outlives the attempt's finish. Thread-safe.
final class StepTrail {
    static let maxSteps = 40
    private static let origin = ContinuousClock.now

    let widget: SdkWidget
    let paymentId: String
    private let lock = NSLock()
    private var heldCharge3dsId: String?
    private let uptime: () -> Int64
    private let startedAt: Int64
    private var nextSeq = 1
    private var terminalCount = 0
    private var backgroundedAt: Int64?
    private var removed = false

    init(_ attempt: PaymentAttempt, uptime: @escaping () -> Int64 = StepTrail.monotonicMs) {
        widget = attempt.widget
        paymentId = attempt.id
        heldCharge3dsId = attempt.charge3dsId
        self.uptime = uptime
        startedAt = uptime()
    }

    var charge3dsId: String? {
        lock.withLock { heldCharge3dsId }
    }

    var hasTerminal: Bool {
        lock.withLock { terminalCount > 0 }
    }

    var isRemoved: Bool {
        lock.withLock { removed }
    }

    func noteBackground() {
        lock.withLock { backgroundedAt = uptime() }
    }

    func takeBackgroundMs() -> Int64? {
        lock.withLock {
            defer { backgroundedAt = nil }
            return backgroundedAt.map { max(0, uptime() - $0) }
        }
    }

    func noteCharge3dsId(_ charge3dsId: String?) {
        lock.withLock {
            if heldCharge3dsId == nil, let charge3dsId, !charge3dsId.isEmpty {
                heldCharge3dsId = charge3dsId
            }
        }
    }

    func next(_ name: TelemetryEvent.StepName, terminal: Bool,
              _ fields: () -> TelemetryEvent.StepFields) -> TelemetryEvent.Step? {
        lock.lock()
        defer { lock.unlock() }
        let repeated = name == .widgetRemoved && removed
        removed = removed || name == .widgetRemoved
        guard nextSeq <= Self.maxSteps, !repeated else {
            return nil
        }
        defer { nextSeq += 1 }
        if terminal {
            terminalCount += 1
        }
        var own = fields()
        own.terminalIndex = terminal ? terminalCount : nil
        return TelemetryEvent.Step(name: name, seq: nextSeq, elapsedMs: max(0, uptime() - startedAt),
                                   charge3dsId: heldCharge3dsId, fields: own)
    }

    static func monotonicMs() -> Int64 {
        let elapsed = origin.duration(to: .now).components
        return elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000
    }
}
