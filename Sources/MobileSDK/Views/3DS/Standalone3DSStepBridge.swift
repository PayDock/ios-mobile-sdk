//
//  Standalone3DSStepBridge.swift
//  MobileSDK
//
//  Copyright © 2026 Paydock Ltd.

import Foundation
import PaydockTelemetry
@preconcurrency import WebKit

final class Standalone3DSStepBridge: NSObject, WKScriptMessageHandler {
    static let handlerName = "PayDockMobileSDKSteps"
    static let maxDurationMs = 600_000
    static let maxMessageLength = 200

    private static let stepNames: [String: TelemetryEvent.StepName] = [
        "page_html_loaded": .pageHtmlLoaded, "client_sdk_loaded": .clientSdkLoaded,
        "load_called": .loadCalled, "load_failed": .loadFailed, "error_detail": .errorDetail
    ]
    private static let errorNames: Set<String> = ["Error", "TypeError", "ReferenceError", "RangeError", "SyntaxError"]

    static let pageStartScript = """
        <script>
            try {
                var paydockStepPageId = crypto.randomUUID();
                var paydockStepStartedAt = performance.now();
                var paydockStepLoadFailed = false;
                var paydockPostStep = function (step, fields) {
                    var message = fields || {};
                    message.step = step;
                    message.pageId = paydockStepPageId;
                    window.webkit.messageHandlers.\(handlerName).postMessage(message);
                };
                paydockPostStep("page_html_loaded");
                window.addEventListener("error", function (event) {
                    try {
                        if (paydockStepLoadFailed) {
                            return;
                        }
                        paydockStepLoadFailed = true;
                        var name = event && event.error ? event.error.name : undefined;
                        paydockPostStep("load_failed", typeof name === "string" ? { errorName: name } : {});
                    } catch (e) {}
                }, { passive: true });
            } catch (e) {}
        </script>
        """

    static let clientSdkScript = """
        <script>
            try {
                if (typeof window.\(Constants.clientSdkType) !== "undefined") {
                    var paydockStepFields = { durationMs: Math.round(performance.now() - paydockStepStartedAt) };
                    var paydockStepVersion = \(ClientSdkVersionReader.versionScript);
                    if (typeof paydockStepVersion === "string") {
                        paydockStepFields.version = paydockStepVersion;
                    }
                    paydockPostStep("client_sdk_loaded", paydockStepFields);
                    if (!paydockStepLoadFailed) {
                        paydockPostStep("load_called");
                    }
                    canvas3ds.on("error", function (data) {
                        try {
                            var error = data && data.error ? data.error : {};
                            var gateway = (error.details && error.details.messages && error.details.messages[0]) || {};
                            var errorCode = typeof error.error_code === "string" ? error.error_code : error.code;
                            var processCode = typeof error.process_error_code === "string"
                                ? error.process_error_code : gateway.gateway_specific_code;
                            var message = typeof error.error_description === "string" ? error.error_description : error.message;
                            var codes = {};
                            if (typeof errorCode === "string") {
                                codes.errorCode = errorCode;
                            }
                            if (typeof processCode === "string") {
                                codes.processCode = processCode;
                            }
                            if (typeof message === "string") {
                                codes.message = message;
                            }
                            if (codes.errorCode || codes.processCode || codes.message) {
                                paydockPostStep("error_detail", codes);
                            }
                        } catch (e) {}
                    });
                }
            } catch (e) {}
        </script>
        """

    private weak var coordinator: Standalone3DSWidget.Coordinator?

    init(_ coordinator: Standalone3DSWidget.Coordinator) {
        self.coordinator = coordinator
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame else {
            return
        }
        handle(message.body)
    }

    func handle(_ body: Any) {
        guard let data = body as? [String: Any], let name = Self.stepNames[data["step"] as? String ?? ""],
              let pageId = data["pageId"] as? String, UUID(uuidString: pageId) != nil else {
            return
        }
        let version = data["version"], duration = data["durationMs"]
        guard version == nil || version is String,
              duration == nil || (0...Self.maxDurationMs).contains(duration as? Int ?? -1) else {
            return
        }
        let errorCode = name == .errorDetail ? Self.code(data["errorCode"]) : nil
        let processCode = name == .errorDetail ? Self.code(data["processCode"]) : nil
        let errorMessage = name == .errorDetail ? Self.text(data["message"]) : nil
        guard name != .errorDetail || errorCode != nil || processCode != nil || errorMessage != nil else {
            return
        }
        let isLoaded = name == .clientSdkLoaded
        let reported = data["errorName"] as? String ?? ""
        let errorName = Self.errorNames.contains(reported) ? reported : "other"
        SdkTelemetry.step(coordinator?.steps, name,
                          .init(durationMs: isLoaded ? (duration as? Int).map(Int64.init) : nil,
                                errorName: name == .loadFailed ? errorName : nil,
                                pageId: pageId.lowercased(), clientSdkVersion: isLoaded ? version as? String : nil,
                                errorCode3ds: errorCode, processCode3ds: processCode, errorMessage3ds: errorMessage))
    }

    private static func code(_ value: Any?) -> String? {
        guard let code = value as? String, code.range(of: "^[A-Za-z0-9_.-]{1,64}\\z", options: .regularExpression) != nil else {
            return nil
        }
        return code
    }

    private static func text(_ value: Any?) -> String? {
        let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : String(text.prefix(maxMessageLength))
    }
}
