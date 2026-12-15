import SwiftUI
import UIKit

/// 配色沿用 App 圖示的深藍＋青色（與互動原型一致）
enum Theme {
    static let background = Color(hex: 0x0B0F17)
    static let card = Color(hex: 0x141B27)
    static let cardBorder = Color(hex: 0x232D3F)
    static let control = Color(hex: 0x1B2433)
    static let controlBorder = Color(hex: 0x2C3850)
    static let inset = Color(hex: 0x0E131C)
    static let divider = Color(hex: 0x1F2838)

    static let accent = Color(hex: 0x7DD3FC)
    static let onAccent = Color(hex: 0x0B0F17)

    static let textPrimary = Color(hex: 0xF1F5F9)
    static let textSecondary = Color(hex: 0x94A3B8)
    static let textTertiary = Color(hex: 0x8A97AB)
    static let textMuted = Color(hex: 0xA9B6C8)
    static let icon = Color(hex: 0xCBD5E1)

    static let captionNewest = Color(hex: 0xF8FAFC)
    static let captionOlder = Color(hex: 0xB4C0D0)
    static let captionSource = Color(hex: 0x8E9BB0)
    static let draft = Color(hex: 0xA9B6C8)

    static let okText = Color(hex: 0x86EFAC)
    static let okBackground = Color(hex: 0x12261F)
    static let okDot = Color(hex: 0x4ADE80)
    static let warning = Color(hex: 0xFBBF24)
    static let idleDot = Color(hex: 0x64748B)
    static let meterIdle = Color(hex: 0x334155)

    /// 提示橫幅的樣式
    struct BannerStyle {
        let background: Color
        let border: Color
        let title: Color
        let text: Color
    }

    static let infoBanner = BannerStyle(
        background: Color(hex: 0x111C2B), border: Color(hex: 0x23405E),
        title: Color(hex: 0xBAE6FD), text: Color(hex: 0x94A3B8)
    )
    static let warningBanner = BannerStyle(
        background: Color(hex: 0x2A2110), border: Color(hex: 0x5B4515),
        title: Color(hex: 0xFCD34D), text: Color(hex: 0xE5D3A8)
    )
    static let errorBanner = BannerStyle(
        background: Color(hex: 0x2A1215), border: Color(hex: 0x5B1F25),
        title: Color(hex: 0xFCA5A5), text: Color(hex: 0xF1C9C9)
    )

    /// UIKit 元件（分段控制、導覽列）跟著配色
    static func configureAppearance() {
        let segmented = UISegmentedControl.appearance()
        segmented.selectedSegmentTintColor = UIColor(accent)
        segmented.backgroundColor = UIColor(inset)
        segmented.setTitleTextAttributes([.foregroundColor: UIColor(onAccent)], for: .selected)
        segmented.setTitleTextAttributes([.foregroundColor: UIColor(icon)], for: .normal)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}

extension View {
    /// iOS 17 起依語言選字形（簡體字用簡體字形、繁體字用繁體字形）；iOS 16 由系統決定
    @ViewBuilder
    func chineseTypesetting(_ locale: Locale) -> some View {
        if #available(iOS 17.0, *) {
            self.typesettingLanguage(locale.language)
        } else {
            self
        }
    }
}
