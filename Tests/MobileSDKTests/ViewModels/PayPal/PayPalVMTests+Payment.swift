//
//  PayPalVMTests+Payment.swift
//  MobileSDK
//
//  Copyright © 2026 Paydock Ltd.

import XCTest
@testable import MobileSDK
@testable import NetworkingLib
@testable import DataCharges
@testable import DataGateways
import PayPalWebPayments
import CorePayments
import PaydockTelemetry

/// D24: the button tap starts the attempt; the capture finishes it as a success, a cancellation (the checkout's, or
/// the app not active) as cancelled, and every failure path as an error with its code. In a file of its own:
/// `PayPalWebPayments` declares a `PayPalError` of its own. `tearDown` rebinds the no-op.
extension PayPalVMTests {

    /// A view model whose token request gives `tokenResult` (a token by default). With `withAttempt`, its payment
    /// attempt is open, as after `handleButtonTap()`.
    private func makePaymentVM(gatewayService: GatewayService? = nil,
                               tokenResult: Result<WalletTokenResult, WalletTokenError> = .success(.init(token: "test_token")),
                               withAttempt: Bool = true,
                               expectation: XCTestExpectation? = nil) -> PayPalVM {
        let viewModel = PayPalVM(
            config: config,
            viewState: viewState,
            tokenRequest: { completion in completion(tokenResult) },
            chargesService: mockChargesService,
            gatewayService: gatewayService ?? mockGatewayService,
            loadingDelegate: loadingDelegate,
            eventDelegate: eventDelegate,
            completion: { result in
                self.completionResult = result
                expectation?.fulfill()
            }
        )
        if withAttempt {
            viewModel.payment = SdkTelemetry.startPayment(.payPal)
            viewModel.steps = SdkTelemetry.startSteps(viewModel.payment)
        }
        return viewModel
    }

    private static let serverError = ErrorRes(status: 500, error: .init(message: "Test Error", code: "TEST", details: nil),
                                              resource: nil, errorSummary: nil)

    func testPayment_ButtonTap_StartsAnAttempt_AndAWalletTokenFailureFinishesItWithItsCode() async {
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()
        let expectation = XCTestExpectation(description: "failure")
        viewModel = makePaymentVM(tokenResult: .failure(.initialisingWalletToken(reason: "Token error")),
                                  withAttempt: false, expectation: expectation)

        viewModel.handleButtonTap()
        await fulfillment(of: [expectation], timeout: 2.0)

        guard case .failure(.initialisingWalletToken) = completionResult else {
            return XCTFail("Expected initialisingWalletToken, got: \(String(describing: completionResult))")
        }
        XCTAssertEqual(telemetry.payments, [.started(.payPal), .finished(.payPal, .error, "PAYPAL_WALLET_TOKEN_ERROR")])
        XCTAssertEqual(telemetry.sdkErrors, [])
        XCTAssertTrue(telemetry.paymentsArePaired)
        XCTAssertNil(viewModel.payment)
    }

    #if DEBUG
    /// Debug only: it sets the token through the debug-only `test_setToken`.
    func testPayment_Capture_FinishesAsASuccess_AndDeliversAsBefore() async {
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()
        let expectation = XCTestExpectation(description: "success")
        viewModel = makePaymentVM(expectation: expectation)
        viewModel.test_setToken("test_token")

        viewModel.capturePayPalPayment(paymentMethodId: "test_payment_method", payerId: "test_payer")
        await fulfillment(of: [expectation], timeout: 2.0)

        guard case .success(let response) = completionResult else {
            return XCTFail("Expected success, got: \(String(describing: completionResult))")
        }
        XCTAssertEqual(response.status, "complete")
        XCTAssertEqual(telemetry.payments, [.started(.payPal), .finished(.payPal, .success, nil)])
        XCTAssertTrue(telemetry.paymentsArePaired)
    }

    /// Debug only: it sets the token through the debug-only `test_setToken`.
    func testPayment_CaptureFailures_FinishAsAnErrorWithTheirCodes() async {
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()
        let configure: [(ChargesMockService) -> Void] = [
            { $0.shouldReturnError = true; $0.errorToReturn = Self.serverError },
            { $0.shouldThrowUnknownError = true }
        ]

        for setUp in configure {
            mockChargesService = ChargesMockService()
            setUp(mockChargesService)
            let expectation = XCTestExpectation(description: "failure")
            viewModel = makePaymentVM(expectation: expectation)
            viewModel.test_setToken("test_token")

            viewModel.capturePayPalPayment(paymentMethodId: "test_payment_method", payerId: "test_payer")
            await fulfillment(of: [expectation], timeout: 2.0)

            guard case .failure = completionResult else { return XCTFail("Expected a failure") }
        }

        XCTAssertEqual(telemetry.payments, [
            .started(.payPal), .finished(.payPal, .error, "PAYPAL_CAPTURE_CHARGE_ERROR"),
            .started(.payPal), .finished(.payPal, .error, "PAYPAL_UNKNOWN")
        ])
        XCTAssertTrue(telemetry.paymentsArePaired)
    }
    #endif

    func testPayment_CaptureWithAnEmptyToken_FinishesAsAnError() {
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()
        viewModel = makePaymentVM()

        viewModel.capturePayPalPayment(paymentMethodId: "test_payment_method", payerId: "test_payer")

        guard case .failure(.unknownError(nil)) = completionResult else {
            return XCTFail("Expected unknownError(nil), got: \(String(describing: completionResult))")
        }
        XCTAssertEqual(telemetry.payments, [.started(.payPal), .finished(.payPal, .error, "PAYPAL_UNKNOWN")])
    }

    func testPayment_ClientIdFailures_FinishAsAnErrorWithTheirCodes() async {
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()
        mockGatewayService.shouldReturnError = true
        mockGatewayService.errorToReturn = Self.serverError

        viewModel = makePaymentVM()
        _ = await viewModel.getClientId()
        viewModel = makePaymentVM(gatewayService: FailingGatewayService())
        _ = await viewModel.getClientId()

        XCTAssertEqual(telemetry.payments, [
            .started(.payPal), .finished(.payPal, .error, "PAYPAL_CLIENT_ID_ERROR"),
            .started(.payPal), .finished(.payPal, .error, "PAYPAL_UNKNOWN")
        ])
        XCTAssertTrue(telemetry.paymentsArePaired)
    }

    func testPayment_OrderIdFailures_FinishAsAnErrorWithTheirCodes() async {
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()

        mockChargesService.shouldReturnError = true
        mockChargesService.errorToReturn = Self.serverError
        viewModel = makePaymentVM()
        _ = await viewModel.getOrderId(token: "test_token")
        mockChargesService = ChargesMockService()
        mockChargesService.shouldThrowUnknownError = true
        viewModel = makePaymentVM()
        _ = await viewModel.getOrderId(token: "test_token")

        XCTAssertEqual(telemetry.payments, [
            .started(.payPal), .finished(.payPal, .error, "PAYPAL_FETCH_ORDER_ERROR"),
            .started(.payPal), .finished(.payPal, .error, "PAYPAL_UNKNOWN")
        ])
        XCTAssertTrue(telemetry.paymentsArePaired)
    }

    /// The app-not-active path is reachable only when the test host is not active.
    func testPayment_AppNotActive_FinishesAsCancelled() async throws {
        try XCTSkipIf(UIApplication.shared.applicationState == .active,
                      "the test host is active: the checkout would open")
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()
        let expectation = XCTestExpectation(description: "cancelled")
        viewModel = makePaymentVM(withAttempt: false, expectation: expectation)

        viewModel.handleButtonTap()
        await fulfillment(of: [expectation], timeout: 2.0)

        guard case .failure(.userCancelled) = completionResult else {
            return XCTFail("Expected userCancelled, got: \(String(describing: completionResult))")
        }
        XCTAssertEqual(telemetry.payments, [.started(.payPal), .finished(.payPal, .cancelled, nil)])
    }

    func testPayment_CheckoutCancelled_FinishesAsCancelled_AndDeliversAsBefore() {
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()
        viewModel = makePaymentVM()

        viewModel.handlePayPalError(PayPalWebPayments.PayPalError.checkoutCanceledError)

        guard case .failure(.userCancelled) = completionResult else {
            return XCTFail("Expected userCancelled, got: \(String(describing: completionResult))")
        }
        XCTAssertEqual(telemetry.payments, [.started(.payPal), .finished(.payPal, .cancelled, nil)])
    }

    func testPayment_CheckoutErrors_FinishAsAnErrorWithTheirCodes() {
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()

        viewModel = makePaymentVM()
        viewModel.handlePayPalError(PayPalWebPayments.PayPalError.payPalURLError)
        guard case .failure(.sdkException) = completionResult else { return XCTFail("Expected sdkException") }
        viewModel = makePaymentVM()
        viewModel.handlePayPalError(NSError(domain: "Other", code: 1))
        guard case .failure(.unknownError(nil)) = completionResult else { return XCTFail("Expected unknownError(nil)") }

        XCTAssertEqual(telemetry.payments, [
            .started(.payPal), .finished(.payPal, .error, "PAYPAL_SDK_EXCEPTION"),
            .started(.payPal), .finished(.payPal, .error, "PAYPAL_UNKNOWN")
        ])
        XCTAssertTrue(telemetry.paymentsArePaired)
    }

    private typealias StepReport = RecordingTelemetry.StepReport

    private func failedStep(_ code: String, api: ErrorRes? = nil, seq: Int = 1) -> StepReport {
        StepReport(name: .widgetFailed, seq: seq,
                   fields: .init(errorCode: code, apiStatus: api?.status, apiErrorCode: api?.error?.code))
    }

    func testSteps_WalletTokenFailure_GivesOneWidgetFailedWithItsCode() async {
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()
        let expectation = XCTestExpectation(description: "failure")
        viewModel = makePaymentVM(tokenResult: .failure(.initialisingWalletToken(reason: "Token error")),
                                  withAttempt: false, expectation: expectation)

        viewModel.handleButtonTap()
        await fulfillment(of: [expectation], timeout: 2.0)

        XCTAssertEqual(telemetry.steps, [failedStep("PAYPAL_WALLET_TOKEN_ERROR")])
        XCTAssertEqual(telemetry.payments, [.started(.payPal), .finished(.payPal, .error, "PAYPAL_WALLET_TOKEN_ERROR")])
    }

    func testSteps_ButtonTapWithAnOrderFailure_GivesTheTokenStepThenWidgetFailedWithTheApiFacts() async {
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()
        mockChargesService.shouldReturnError = true
        mockChargesService.errorToReturn = Self.serverError
        let expectation = XCTestExpectation(description: "failure")
        viewModel = makePaymentVM(withAttempt: false, expectation: expectation)

        viewModel.handleButtonTap()
        await fulfillment(of: [expectation], timeout: 2.0)

        XCTAssertEqual(telemetry.steps, [
            StepReport(name: .walletTokenReceived, seq: 1, fields: .init()),
            failedStep("PAYPAL_FETCH_ORDER_ERROR", api: Self.serverError, seq: 2)
        ])
        XCTAssertEqual(telemetry.payments, [.started(.payPal), .finished(.payPal, .error, "PAYPAL_FETCH_ORDER_ERROR")])
    }

    func testSteps_ClientIdAndOrderIdFailures_GiveOneWidgetFailedEach_WithTheApiFactsOfARequestError() async {
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()

        mockGatewayService.shouldReturnError = true
        mockGatewayService.errorToReturn = Self.serverError
        viewModel = makePaymentVM()
        _ = await viewModel.getClientId()
        viewModel = makePaymentVM(gatewayService: FailingGatewayService())
        _ = await viewModel.getClientId()
        mockChargesService.shouldReturnError = true
        mockChargesService.errorToReturn = Self.serverError
        viewModel = makePaymentVM()
        _ = await viewModel.getOrderId(token: "test_token")
        mockChargesService = ChargesMockService()
        mockChargesService.shouldThrowUnknownError = true
        viewModel = makePaymentVM()
        _ = await viewModel.getOrderId(token: "test_token")

        XCTAssertEqual(telemetry.steps, [
            failedStep("PAYPAL_CLIENT_ID_ERROR", api: Self.serverError),
            failedStep("PAYPAL_UNKNOWN"),
            failedStep("PAYPAL_FETCH_ORDER_ERROR", api: Self.serverError),
            failedStep("PAYPAL_UNKNOWN")
        ])
    }

    func testSteps_RequestWithNoAttempt_GivesNoStep() async {
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()
        mockChargesService.shouldReturnError = true
        mockChargesService.errorToReturn = Self.serverError
        viewModel = makePaymentVM(withAttempt: false)

        _ = await viewModel.getOrderId(token: "test_token")

        XCTAssertEqual(telemetry.steps, [])
    }

    func testSteps_CaptureWithAnEmptyToken_GivesOneWidgetFailed() {
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()
        viewModel = makePaymentVM()

        viewModel.capturePayPalPayment(paymentMethodId: "test_payment_method", payerId: "test_payer")

        XCTAssertEqual(telemetry.steps, [failedStep("PAYPAL_UNKNOWN")])
    }

    #if DEBUG
    func testSteps_CaptureSuccess_GivesCaptureStarted_AndTheSamePayments() async {
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()
        let expectation = XCTestExpectation(description: "success")
        viewModel = makePaymentVM(expectation: expectation)
        viewModel.test_setToken("test_token")

        viewModel.capturePayPalPayment(paymentMethodId: "test_payment_method", payerId: "test_payer")
        await fulfillment(of: [expectation], timeout: 2.0)

        XCTAssertEqual(telemetry.steps, [StepReport(name: .captureStarted, seq: 1, fields: .init())])
        XCTAssertEqual(telemetry.payments, [.started(.payPal), .finished(.payPal, .success, nil)])
    }

    func testSteps_CaptureFailures_GiveCaptureStartedThenWidgetFailed() async {
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()
        let configure: [(ChargesMockService) -> Void] = [
            { $0.shouldReturnError = true; $0.errorToReturn = Self.serverError },
            { $0.shouldThrowUnknownError = true }
        ]

        for setUp in configure {
            mockChargesService = ChargesMockService()
            setUp(mockChargesService)
            let expectation = XCTestExpectation(description: "failure")
            viewModel = makePaymentVM(expectation: expectation)
            viewModel.test_setToken("test_token")

            viewModel.capturePayPalPayment(paymentMethodId: "test_payment_method", payerId: "test_payer")
            await fulfillment(of: [expectation], timeout: 2.0)
        }

        let captureStarted = StepReport(name: .captureStarted, seq: 1, fields: .init())
        XCTAssertEqual(telemetry.steps, [
            captureStarted, failedStep("PAYPAL_CAPTURE_CHARGE_ERROR", api: Self.serverError, seq: 2),
            captureStarted, failedStep("PAYPAL_UNKNOWN", seq: 2)
        ])
    }
    #endif

    func testSteps_AppNotActive_GivesApprovalSkipped_AndNoApprovalStarted() async throws {
        try XCTSkipIf(UIApplication.shared.applicationState == .active,
                      "the test host is active: the checkout would open")
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()
        let expectation = XCTestExpectation(description: "cancelled")
        viewModel = makePaymentVM(withAttempt: false, expectation: expectation)

        viewModel.handleButtonTap()
        await fulfillment(of: [expectation], timeout: 2.0)

        XCTAssertEqual(telemetry.steps, [
            StepReport(name: .walletTokenReceived, seq: 1, fields: .init()),
            StepReport(name: .orderCreated, seq: 2, fields: .init()),
            StepReport(name: .approvalSkipped, seq: 3,
                       fields: .init(inBackground: UIApplication.shared.applicationState == .background))
        ])
    }

    func testSteps_CheckoutCancelled_GivesNoStep() {
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()
        viewModel = makePaymentVM()

        viewModel.handlePayPalError(PayPalWebPayments.PayPalError.checkoutCanceledError)

        XCTAssertEqual(telemetry.steps, [])
        XCTAssertEqual(telemetry.payments, [.started(.payPal), .finished(.payPal, .cancelled, nil)])
    }

    func testSteps_CoreSDKError_GivesApprovalFailedWithItsCodeAndDomain_ThenWidgetFailed_AndNoDescription() {
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()
        viewModel = makePaymentVM()

        viewModel.handlePayPalError(CoreSDKError(code: 7, domain: "TestDomain", errorDescription: "Described failure"))

        XCTAssertEqual(telemetry.steps, [
            StepReport(name: .approvalFailed, seq: 1, fields: .init(payPalErrorCode: 7, payPalErrorDomain: "TestDomain")),
            failedStep("PAYPAL_SDK_EXCEPTION", seq: 2)
        ])
        XCTAssertFalse(String(describing: telemetry.events).contains("Described failure"))
    }

    func testSteps_CoreSDKErrorWithNoCodeOrDomain_GivesApprovalFailedWithNoFields() {
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()
        viewModel = makePaymentVM()

        viewModel.handlePayPalError(CoreSDKError(code: nil, domain: nil, errorDescription: nil))

        XCTAssertEqual(telemetry.steps, [
            StepReport(name: .approvalFailed, seq: 1, fields: .init()),
            failedStep("PAYPAL_SDK_EXCEPTION", seq: 2)
        ])
    }

    func testSteps_OtherCheckoutError_GivesApprovalFailedWithNoFields_ThenWidgetFailed() {
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()
        viewModel = makePaymentVM()

        viewModel.handlePayPalError(NSError(domain: "Other", code: 1))

        XCTAssertEqual(telemetry.steps, [
            StepReport(name: .approvalFailed, seq: 1, fields: .init()),
            failedStep("PAYPAL_UNKNOWN", seq: 2)
        ])
    }

    func testSteps_BackgroundAndForegroundDuringAnAttempt_GiveTheirSteps_WithTheTimeAway() {
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()
        var uptime: Int64 = 1_000
        viewModel = makePaymentVM()
        viewModel.steps = viewModel.payment.map { StepTrail($0, uptime: { uptime }) }

        viewModel.appDidEnterBackground()
        uptime += 4_200
        viewModel.appWillEnterForeground()
        viewModel.appWillEnterForeground()

        XCTAssertEqual(telemetry.steps, [
            StepReport(name: .appBackgrounded, seq: 1, fields: .init()),
            StepReport(name: .appForegrounded, seq: 2, fields: .init(durationMs: 4_200)),
            StepReport(name: .appForegrounded, seq: 3, fields: .init())
        ])
        XCTAssertEqual(telemetry.payments, [.started(.payPal)])
        XCTAssertNil(completionResult)
    }

    func testSteps_BackgroundAndForegroundWithNoAttempt_GiveNoStep() {
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()
        viewModel = makePaymentVM(withAttempt: false)

        viewModel.appDidEnterBackground()
        viewModel.appWillEnterForeground()

        XCTAssertEqual(telemetry.events, [])
    }

    func testSteps_BackgroundAndForegroundAfterTheFinish_GiveNoStep() {
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()
        viewModel = makePaymentVM()

        viewModel.appDidEnterBackground()
        viewModel.handlePayPalError(PayPalWebPayments.PayPalError.checkoutCanceledError)
        viewModel.appWillEnterForeground()
        viewModel.appDidEnterBackground()
        viewModel.appWillEnterForeground()

        XCTAssertEqual(telemetry.steps.map(\.name), [.appBackgrounded])
        XCTAssertEqual(telemetry.payments, [.started(.payPal), .finished(.payPal, .cancelled, nil)])
    }

    func testSteps_HoldNoWalletTokenOrMessageText() async {
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()
        mockChargesService.shouldReturnError = true
        mockChargesService.errorToReturn = Self.serverError
        let expectation = XCTestExpectation(description: "failure")
        viewModel = makePaymentVM(tokenResult: .success(.init(token: "wallet_secret")), withAttempt: false,
                                  expectation: expectation)

        viewModel.handleButtonTap()
        await fulfillment(of: [expectation], timeout: 2.0)

        let steps = String(describing: telemetry.steps)
        XCTAssertEqual(telemetry.steps.count, 2)
        XCTAssertFalse(steps.contains("wallet_secret"))
        XCTAssertFalse(steps.contains("Test Error"))
    }
}

/// A gateway service whose client ID request fails without a request error.
private struct FailingGatewayService: GatewayService {
    func getClientId(gatewayId: String, widgetAccessToken: String) async throws -> String {
        throw NSError(domain: "MockError", code: -1)
    }
}
