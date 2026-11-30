//
//  ButtonStyle.swift
//  MobileSDK
//
//  Copyright © 2024 Paydock Ltd.
//  Created by Domagoj Grizelj on 25.10.2024..
//

import Foundation
import SwiftUI

enum SDKButtonStyle {

    case custom(CustomButtonStyle)

    var isDisabled: Bool {
        switch self {
        case .custom(let style):
            return style.isDisabled
        }
    }

    var textColour: Color {
        switch self {
        case .custom(let style):
            return style.appearance.colors.text
        }
    }

    var loaderColor: Color {
        switch self {
        case .custom(let style):
            return style.appearance.loader.spinnerColor
        }
    }

    var imageColor: Color {
        switch self {
        case .custom(let style):
            return style.appearance.colors.image
        }
    }

    var image: Image? {
        switch self {
        case .custom(let style):
            return style.appearance.icon
        }
    }
}
