//
//  TelemetryReducerReportTimeTests.swift
//  PaydockTelemetryTests
//
//  Copyright © 2026 Paydock Ltd. All rights reserved.

import Foundation
import PaydockTelemetry
import XCTest

/// MD-117: the intent's times are the report's; `reduce`'s are the queue's.
final class TelemetryReducerReportTimeTests: XCTestCase {

    private typealias Limits = TelemetryLimits

    private static let start: Int64 = 1_700_000_000_000
    private static let scheduleFlush = TelemetryEffect.scheduleFlush(delayMilliseconds: TelemetryLimits.flushIntervalMilliseconds)
    private static let export = TelemetryEffect.export(maxRecords: TelemetryLimits.batchMaxRecords)
    private static let started = TelemetryEvent.paymentStarted(widget: "CardDetailsWidget", paymentId: "payment-a")

    private let initial = TelemetryState(enabled: true, sessionId: "session")
    private let sequence = RecordSequence()

    func testAStartAndAFinishReducedLate_GiveTheDurationBetweenTheReports_AndTheReportTimes() {
        let started = reduce(initial, .reported(Self.started, now: Self.start, elapsed: 1_000),
                             now: Self.start + 74_000, elapsed: 75_000)
        XCTAssertEqual(started.effects, [.persist(pending(1, Self.started)), Self.scheduleFlush])
        XCTAssertEqual(started.state.openPayments, [TelemetryState.OpenPayment(id: "payment-a", startedAt: 1_000)])

        let finished = reduce(started.state, .reported(Self.finished(), now: Self.start + 60_000, elapsed: 61_000),
                              now: Self.start + 74_001, elapsed: 75_001)

        XCTAssertEqual(finished.effects, [.persist(pending(2, Self.finished(durationMs: 60_000), at: Self.start + 60_000))])
    }

    func testAFinishReportedBeforeItsStart_GivesZero() {
        let started = reduce(initial, .reported(Self.started, now: Self.start + 5, elapsed: 5_000),
                             now: Self.start + 9, elapsed: 9_000).state

        let finished = reduce(started, .reported(Self.finished(), now: Self.start, elapsed: 1_000),
                              now: Self.start + 10, elapsed: 10_000)

        XCTAssertEqual(finished.effects.first, .persist(pending(2, Self.finished(durationMs: 0))))
    }

    func testTheHour_TheExportTime_AndTheNotice_KeepTheQueuesTimes() {
        var state = initial
        state.pending = Limits.flushThreshold - 1
        let report = TelemetryIntent.reported(TelemetryFixtures.crash(), now: Self.start, elapsed: 1_000)

        let exported = reduce(state, report, now: Self.start + 14_000, elapsed: 15_000)

        XCTAssertEqual(exported.effects, [.persist(pending(1, TelemetryFixtures.crash())), Self.export])
        XCTAssertEqual(exported.state.windowStart, 15_000)
        XCTAssertEqual(exported.state.lastExport, Self.start + 14_000)

        var capped = exported.state
        capped.createdInWindow = Limits.hourlyCap
        let dropped = reduce(capped, report, now: Self.start + 14_001, elapsed: 15_001)
        let notice = PendingRecord(id: "session-2", sessionId: "session", event: .dropped(reason: .rateLimit, count: 1),
                                   createdAt: Self.start + 14_001)
        XCTAssertEqual(dropped.effects, [.drop(.rateLimit), .persist(notice), Self.scheduleFlush])

        let rolled = reduce(capped, report, now: Self.start + 14_002, elapsed: 15_000 + Limits.hourMilliseconds)
        XCTAssertEqual(rolled.state.windowStart, 15_000 + Limits.hourMilliseconds)
        XCTAssertEqual(rolled.state.createdInWindow, 1)
    }

    // MARK: - Helpers

    private func reduce(_ state: TelemetryState, _ intent: TelemetryIntent, now: Int64, elapsed: Int64)
        -> (state: TelemetryState, effects: [TelemetryEffect]) {
        TelemetryReducer.reduce(state, intent, now: now, elapsed: elapsed, sequence: sequence)
    }

    private func pending(_ sequence: Int, _ event: TelemetryEvent,
                         at createdAt: Int64 = TelemetryReducerReportTimeTests.start) -> PendingRecord {
        PendingRecord(id: "session-\(sequence)", sessionId: "session", event: event, createdAt: createdAt)
    }

    private static func finished(durationMs: Int64? = nil) -> TelemetryEvent {
        .paymentFinished(widget: "CardDetailsWidget", paymentId: "payment-a", outcome: .cancelled, durationMs: durationMs)
    }
}
