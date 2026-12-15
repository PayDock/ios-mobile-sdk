//
//  PayPalVMTests+ChargeStatus.swift
//  MobileSDK
//
//  Copyright © 2026 Paydock Ltd.

import XCTest
@testable import MobileSDK
@testable import DataCharges
import PaydockTelemetry

#if DEBUG
/// § 5.9 (MD-122): a capture that answered 2xx finishes the attempt by the charge status in its response, and the
/// merchant receives the same success either way. Debug only: the token is set through the debug-only `test_setToken`.
/// `tearDown` rebinds the no-op.
extension PayPalVMTests {

    /// Captures with an open attempt against a capture response of `status`; gives what the merchant received.
    private func capture(status: String) async -> Result<ChargeResponse, PayPalError>? {
        let expectation = XCTestExpectation(description: "capture")
        mockChargesService.walletCaptureResult = WalletCaptureChargeData(status: status, amount: 50.0, currency: "AUD")
        completionResult = nil
        viewModel = PayPalVM(
            config: config,
            viewState: viewState,
            tokenRequest: { completion in completion(.success(.init(token: "test_token"))) },
            chargesService: mockChargesService,
            gatewayService: mockGatewayService,
            loadingDelegate: loadingDelegate,
            eventDelegate: eventDelegate,
            completion: { result in
                self.completionResult = result
                expectation.fulfill()
            }
        )
        viewModel.payment = SdkTelemetry.startPayment(.payPal)
        viewModel.steps = SdkTelemetry.startSteps(viewModel.payment)
        viewModel.test_setToken("test_token")

        viewModel.capturePayPalPayment(paymentMethodId: "test_payment_method", payerId: "test_payer")
        await fulfillment(of: [expectation], timeout: 2.0)
        return completionResult
    }

    func testChargeStatus_AnInreviewCapture_FinishesAsUnconfirmedWithTheStatus_AndDeliversTheSameSuccess() async {
        let telemetry = RecordingTelemetry()
        telemetry.bindAsCurrent()

        let delivered = await capture(status: "inreview")

        guard case .success(let response) = delivered else {
            return XCTFail("Expected success, got: \(String(describing: delivered))")
        }
        XCTAssertEqual(response.status, "inreview")
        XCTAssertEqual(response.amount, 50.0)
        XCTAssertEqual(response.currency, "AUD")
        XCTAssertEqual(telemetry.payments, [.started(.payPal), .finished(.payPal, .unconfirmed, nil)])
        XCTAssertEqual(telemetry.chargeStatuses, [.inreview])
        XCTAssertTrue(telemetry.paymentsArePaired)
        XCTAssertEqual(telemetry.steps.map(\.name), [.captureStarted])
        XCTAssertEqual(telemetry.sdkErrors, [])
        XCTAssertNil(viewModel.payment)
        XCTAssertFalse(viewModel.isLoading)
    }

    func testChargeStatus_EachCaptureStatus_FinishesByTheRule_AndDeliversASuccessWithItsStatus() async {
        let cases: [(status: String, finish: CapturedCharge.Finish)] = [
            ("complete", (.success, .complete)), ("pending", (.success, .pending)), ("inreview", (.unconfirmed, .inreview)),
            ("wallet_initialized", (.unconfirmed, .walletInitialized)), ("raw_status_text", (.success, nil))
        ]

        for (status, finish) in cases {
            let telemetry = RecordingTelemetry()
            telemetry.bindAsCurrent()

            let delivered = await capture(status: status)

            guard case .success(let response) = delivered else {
                return XCTFail("\(status): expected success, got: \(String(describing: delivered))")
            }
            XCTAssertEqual(response.status, status)
            XCTAssertEqual(telemetry.payments, [.started(.payPal), .finished(.payPal, finish.outcome, nil)], status)
            XCTAssertEqual(telemetry.chargeStatuses, [finish.chargeStatus], status)
            XCTAssertFalse(String(describing: telemetry.events).contains("raw_status_text"), status)
        }
    }
}
#endif
