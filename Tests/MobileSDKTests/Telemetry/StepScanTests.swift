//
//  StepScanTests.swift
//  MobileSDK
//
//  Copyright © 2026 Paydock Ltd.

import Foundation
import XCTest

final class StepScanTests: XCTestCase {

    private static let sources = "Sources/MobileSDK"
    private static let telemetryDirectory = "Sources/MobileSDK/Telemetry/"
    private static let allowed = [
        "Sources/MobileSDK/Views/CardDetails/",
        "Sources/MobileSDK/Views/3DS/Standalone3DSWidget.swift",
        "Sources/MobileSDK/Views/3DS/Standalone3DSStepBridge.swift",
        "Sources/MobileSDK/Views/PayPal/",
        telemetryDirectory
    ]

    private static let stepCounts: [String: Int] = [
        "Sources/MobileSDK/Views/PayPal/PayPalVM.swift": 18,
        "Sources/MobileSDK/Views/CardDetails/CardDetailsVM.swift": 4,
        "Sources/MobileSDK/Views/3DS/Standalone3DSStepBridge.swift": 1,
        "Sources/MobileSDK/Views/3DS/Standalone3DSWidget.swift": 16
    ]

    private static let lifecycleFiles: Set<String> = [
        "Sources/MobileSDK/Views/CardDetails/CardDetailsVM.swift",
        "Sources/MobileSDK/Views/3DS/Standalone3DSWidget.swift",
        "Sources/MobileSDK/Views/PayPal/PayPalVM.swift"
    ]

    private static let seamCall = SourceScan.makeRegex(#"\bSdkTelemetry\.(step|stepFailed)\("#)
    private static let lifecycleCall = SourceScan.makeRegex(#"\bSdkTelemetry\.(appBackgrounded|appForegrounded)\("#)
    private static let anyCall = SourceScan.makeRegex(
        #"\b(startSteps|noteStepCharge3dsId|stepFailed|appBackgrounded|appForegrounded)\(|\bSdkTelemetry\.step\("#
    )

    func testThePatterns_MatchTheSeamCalls() {
        for call in ["SdkTelemetry.step(trail, .pageFinished)", "SdkTelemetry.stepFailed(trail, error)"] {
            XCTAssertEqual(SourceScan.count(Self.seamCall, in: [call]), 1, call)
            XCTAssertTrue(SourceScan.matches(Self.anyCall, call), call)
        }
        for call in ["startSteps(attempt)", "noteStepCharge3dsId(id, on: trail)"] {
            XCTAssertTrue(SourceScan.matches(Self.anyCall, call), call)
        }
        for call in ["SdkTelemetry.appBackgrounded(steps, open: true)", "SdkTelemetry.appForegrounded(steps, open: true)"] {
            XCTAssertEqual(SourceScan.count(Self.lifecycleCall, in: [call]), 1, call)
            XCTAssertEqual(SourceScan.count(Self.seamCall, in: [call]), 0, call)
            XCTAssertTrue(SourceScan.matches(Self.anyCall, call), call)
        }
        XCTAssertFalse(SourceScan.matches(Self.anyCall, "SdkTelemetry.startPayment(.payPal)"))
    }

    func testStepCalls_PerFileCounts() throws {
        let files = try SourceScan.files(under: Self.sources)
        XCTAssertFalse(files.isEmpty, "No .swift file under \(Self.sources): wrong repo root")

        for file in files where !file.path.hasPrefix(Self.telemetryDirectory) {
            XCTAssertEqual(SourceScan.count(Self.seamCall, in: file.code), Self.stepCounts[file.path] ?? 0,
                           "SdkTelemetry.step( and stepFailed( calls in \(file.path)")
            XCTAssertEqual(SourceScan.count(Self.lifecycleCall, in: file.code),
                           Self.lifecycleFiles.contains(file.path) ? 2 : 0,
                           "SdkTelemetry.appBackgrounded( and appForegrounded( calls in \(file.path)")
        }
        for path in Self.stepCounts.keys {
            XCTAssertTrue(files.contains { $0.path == path }, "\(path) is missing")
            XCTAssertTrue(Self.allowed.contains { path.hasPrefix($0) }, "\(path) may not report steps")
        }
    }

    func testNoOtherFile_ReportsSteps() throws {
        for file in try SourceScan.files(under: Self.sources) where !Self.allowed.contains(where: { file.path.hasPrefix($0) }) {
            for (index, line) in file.code.enumerated() where SourceScan.matches(Self.anyCall, line) {
                XCTFail("\(file.path):\(index + 1) reports a step outside the step widgets")
            }
        }
    }
}
