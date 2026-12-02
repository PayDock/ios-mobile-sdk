//
//  MobileSDK.swift
//  MobileSDK
//
//  Copyright © 2026 Paydock Ltd.

import Foundation
import PassKit
import NetworkingLib
import BinProcessing

public class MobileSDK {

    public static let shared = MobileSDK()

    /// This SDK session's ID: a random UUID (e.g. `"7d1c3a9e-5b2f-4e8a-9c6d-0f4b8a2e1d37"`) that every telemetry record
    /// of the session carries. A new one is created each time the SDK starts, i.e. once per app launch, and it never
    /// changes during the session, even when telemetry is off. Store it with your own analytics and include it when you
    /// report an issue, so Paydock can find the matching records. It holds no merchant or customer data. Crashes and
    /// hangs that MetricKit reports are delivered on the next launch and carry that launch's session ID.
    public let sessionId: String
    private(set) var config: MobileSDKConfig?
    private let fontRegistration: FontRegistration
    private let loadedClientSdkVersionLock = NSLock()
    private var _loadedClientSdkVersion: String?

    /// The Client SDK version the most recent widget page reported after loading (e.g. `"v1.150.2"`). Widgets load an
    /// alias of the supported line unless pinned, so this names the release that actually ran. `nil` until a widget
    /// page has reported a version, e.g. when the loaded release does not report one.
    public var loadedClientSdkVersion: String? {
        loadedClientSdkVersionLock.lock()
        defer { loadedClientSdkVersionLock.unlock() }
        return _loadedClientSdkVersion
    }

    // MARK: - Initialisation

    private init(fontRegistration: FontRegistration = FontRegistration()) {
        self.fontRegistration = fontRegistration
        self.sessionId = TelemetryBinding.newSessionId()
        setup()
    }

    private func setup() {
        fontRegistration.registerAllFonts()
    }

    public func configureMobileSDK(config: MobileSDKConfig) {
        self.config = config
        // Once we have setup our config, we are able to setup our networking based on the environment
        setupNetworkLayer()
        TelemetryBinding.bindTelemetry(environment: config.environment, sessionId: sessionId)
        BinProcessing.startBinDataRefreshCoordinator()
        BinProcessing.triggerBinDataRefreshAtSDKInit()
    }

    private func setupNetworkLayer() {
        NetworkingLib.shared.host = Constants.baseURL
    }

    /// Keeps a reported Client SDK version and logs it in debug builds. `nil` leaves the last kept value unchanged.
    func recordLoadedClientSdkVersion(_ version: String?) {
        guard let version else { return }
        loadedClientSdkVersionLock.lock()
        _loadedClientSdkVersion = version
        loadedClientSdkVersionLock.unlock()
        #if DEBUG
        print("[MobileSDK] Client SDK version loaded: \(version)")
        #endif
    }
}

// MARK: - Apple Pay helpers

extension MobileSDK {

    public static func createApplePayRequest(
        amount: Decimal,
        amountLabel: String,
        countryCode: String,
        currencyCode: String,
        merchantIdentifier: String,
        merchantCapabilities: PKMerchantCapability = [.capabilityCredit, .capabilityDebit, .capability3DS],
        supportedNetworks: [PKPaymentNetwork] = [.visa, .masterCard, .amex, .discover],
        requireBillingAddress: Bool = false,
        requireShippingAddress: Bool = false,
        shippingOptions: [PKShippingMethod]? = nil) -> PKPaymentRequest {
            let item = PKPaymentSummaryItem(label: amountLabel, amount: amount as NSDecimalNumber, type: .final)
            let paymentRequest = PKPaymentRequest()
            paymentRequest.paymentSummaryItems = [item]
            paymentRequest.countryCode = countryCode
            paymentRequest.currencyCode = currencyCode
            paymentRequest.merchantIdentifier = merchantIdentifier
            paymentRequest.merchantCapabilities = merchantCapabilities
            paymentRequest.supportedNetworks = supportedNetworks
            paymentRequest.requiredBillingContactFields = requireBillingAddress ? [.name, .postalAddress] : []
            paymentRequest.requiredShippingContactFields = requireShippingAddress
                ? [.phoneNumber, .emailAddress, .postalAddress, .name]
                : []
            paymentRequest.shippingMethods = shippingOptions
            return paymentRequest
    }

    // MARK: - Apple Pay availability

    /// Returns whether the device hardware can make Apple Pay payments, regardless of whether any
    /// cards are enrolled in the Wallet.
    ///
    /// This mirrors the first check performed internally by `ApplePayWidget`. Call it before
    /// constructing the widget to decide whether to offer Apple Pay at all.
    /// - Returns: `true` if the device supports Apple Pay.
    public static func deviceSupportsApplePay() -> Bool {
        PKPaymentAuthorizationController.canMakePayments()
    }

    /// Returns whether the device can make Apple Pay payments with at least one card enrolled in
    /// the Wallet for the given networks and merchant capabilities.
    ///
    /// Use this before constructing `ApplePayWidget` to determine whether the Apple Pay button
    /// would be shown. The defaults match `createApplePayRequest(...)`.
    /// - Parameters:
    ///   - supportedNetworks: The payment networks to check for an enrolled card.
    ///   - merchantCapabilities: The merchant capabilities the enrolled card must support.
    /// - Returns: `true` if Apple Pay can be used with the given networks and capabilities.
    public static func canMakeApplePayPayments(
        supportedNetworks: [PKPaymentNetwork] = [.visa, .masterCard, .amex, .discover],
        merchantCapabilities: PKMerchantCapability = [.capabilityCredit, .capabilityDebit, .capability3DS]
    ) -> Bool {
        PKPaymentAuthorizationController.canMakePayments(
            usingNetworks: supportedNetworks,
            capabilities: merchantCapabilities
        )
    }

    /// Convenience overload that checks availability against the networks and merchant capabilities
    /// of an already-built `PKPaymentRequest` (e.g. the one you pass to `ApplePayWidgetConfig`).
    /// - Parameter request: The payment request whose `supportedNetworks` and `merchantCapabilities`
    ///   are used for the check.
    /// - Returns: `true` if Apple Pay can be used with the request's networks and capabilities.
    public static func canMakeApplePayPayments(for request: PKPaymentRequest) -> Bool {
        canMakeApplePayPayments(
            supportedNetworks: request.supportedNetworks,
            merchantCapabilities: request.merchantCapabilities
        )
    }
}

// MARK: - Helpers

extension MobileSDK {
    public static let bundle: Bundle = .module
}
