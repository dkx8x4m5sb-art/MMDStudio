//
//  StudioDesign.swift
//  MMD Studio
//
//  界面设计系统：设计令牌与标准化控件。
//
//  画布、检查器、浮层面板、风格工作台共用同一套颜色、圆角、间距与
//  控件，不再在各个视图里手写字号和胶囊背景。所有控件默认暗色，
//  命中区域不小于 34pt，重要操作补到 44pt。
//

import SwiftUI
import UIKit

// MARK: - 设计令牌

enum StudioPalette {
    static let accent = Color(red: 0.36, green: 0.90, blue: 0.98)
    static let ink = Color.white
    static let inkSecondary = Color.white.opacity(0.66)
    static let inkTertiary = Color.white.opacity(0.42)
    static let stroke = Color.white.opacity(0.10)
    static let strokeStrong = Color.white.opacity(0.18)
    static let surface = Color.white.opacity(0.075)
    static let surfaceStrong = Color.white.opacity(0.14)
    static let scrim = Color.black.opacity(0.42)
    static let warning = Color(red: 1.00, green: 0.64, blue: 0.30)
    static let danger = Color(red: 1.00, green: 0.38, blue: 0.40)
    static let success = Color(red: 0.36, green: 0.90, blue: 0.58)

    /// 每套画风的主题色，用于画风胶囊与风格工作台强调。
    static func accent(for style: MMDRenderStyle) -> Color {
        switch style {
        case .mmd: return Color(red: 0.40, green: 0.86, blue: 0.96)
        case .genshin: return Color(red: 0.98, green: 0.80, blue: 0.52)
        case .starRail: return Color(red: 0.66, green: 0.74, blue: 1.00)
        case .zenless: return Color(red: 1.00, green: 0.56, blue: 0.26)
        case .realistic: return Color(red: 0.82, green: 0.86, blue: 0.92)
        }
    }
}

enum StudioMetrics {
    static let radiusLarge: CGFloat = 22
    static let radiusMedium: CGFloat = 14
    static let radiusSmall: CGFloat = 10
    static let gutter: CGFloat = 12
    static let cardPadding: CGFloat = 14
    static let hitHeight: CGFloat = 44
}

// MARK: - 容器外观

extension View {
    /// 毛玻璃卡片：圆角 + 细描边 + 可选投影。
    func studioGlass(radius: CGFloat = StudioMetrics.radiusMedium,
                     shadow: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return self
            .background(.ultraThinMaterial, in: shape)
            .overlay(shape.stroke(StudioPalette.stroke, lineWidth: 1))
            .shadow(color: shadow ? Color.black.opacity(0.35) : Color.clear,
                    radius: shadow ? 18 : 0, y: shadow ? 8 : 0)
    }

    /// 胶囊容器。
    func studioCapsule(active: Bool = false, tint: Color = StudioPalette.accent) -> some View {
        self
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(active ? tint.opacity(0.55) : StudioPalette.stroke, lineWidth: 1))
    }
}

struct StudioCard<Content: View>: View {
    var padding: CGFloat = StudioMetrics.cardPadding
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioGlass(radius: StudioMetrics.radiusMedium)
    }
}

// MARK: - 标题与徽标

struct StudioSectionHeader: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.4)
                .foregroundStyle(StudioPalette.inkTertiary)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(StudioPalette.inkTertiary.opacity(0.8))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct StudioBadge: View {
    let text: String
    var tint: Color = StudioPalette.accent

    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.16), in: Capsule())
            .lineLimit(1)
    }
}

struct StudioPanelHeader: View {
    let title: String
    var subtitle: String?
    var onClose: (() -> Void)?

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(StudioPalette.ink.opacity(0.95))
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(StudioPalette.inkTertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if let onClose {
                StudioIconButton(symbol: "xmark", label: "关闭面板", size: 30, action: onClose)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }
}

// MARK: - 按钮

struct StudioChip: View {
    let title: String
    var symbol: String?
    var isActive: Bool = false
    var tint: Color = StudioPalette.accent
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 10, weight: .bold))
                }
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(isActive ? Color.black.opacity(0.88) : StudioPalette.ink.opacity(0.82))
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(isActive ? tint : StudioPalette.surface, in: Capsule())
            .overlay(Capsule().stroke(isActive ? Color.clear : StudioPalette.stroke, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isActive ? .isSelected : AccessibilityTraits())
    }
}

struct StudioIconButton: View {
    let symbol: String
    let label: String
    var isActive: Bool = false
    var tint: Color = StudioPalette.accent
    var size: CGFloat = 36
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.38, weight: .semibold))
                .foregroundStyle(isActive ? tint : StudioPalette.ink.opacity(0.82))
                .frame(width: size, height: size)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().stroke(isActive ? tint.opacity(0.6) : StudioPalette.stroke, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isActive ? .isSelected : AccessibilityTraits())
    }
}

enum StudioButtonStyleKind {
    case filled
    case tinted
    case ghost
    case danger
}

struct StudioActionButton: View {
    let title: String
    var symbol: String?
    var kind: StudioButtonStyleKind = .tinted
    var tint: Color = StudioPalette.accent
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 14)
            .frame(height: 38)
            .frame(maxWidth: .infinity)
            .background(background, in: Capsule())
            .overlay(Capsule().stroke(kind == .ghost ? StudioPalette.stroke : Color.clear, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
    }

    private var foreground: Color {
        switch kind {
        case .filled: return Color.black.opacity(0.88)
        case .tinted: return tint
        case .ghost: return StudioPalette.ink.opacity(0.88)
        case .danger: return StudioPalette.danger
        }
    }

    private var background: Color {
        switch kind {
        case .filled: return tint
        case .tinted: return tint.opacity(0.18)
        case .ghost: return StudioPalette.surface
        case .danger: return StudioPalette.danger.opacity(0.16)
        }
    }
}

// MARK: - 开关与分段控件

struct StudioSwitch: View {
    let isOn: Bool
    var tint: Color = StudioPalette.accent

    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule()
                .fill(isOn ? tint : Color.white.opacity(0.16))
                .frame(width: 42, height: 25)
            Circle()
                .fill(.white)
                .frame(width: 19, height: 19)
                .padding(.horizontal, 3)
                .shadow(color: .black.opacity(0.2), radius: 1, y: 1)
        }
        .animation(.easeOut(duration: 0.16), value: isOn)
    }
}

struct StudioSegmented<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    var tint: Color = StudioPalette.accent

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                let active = option.value == selection
                Button {
                    withAnimation(.easeOut(duration: 0.16)) { selection = option.value }
                } label: {
                    Text(option.title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(active ? Color.black.opacity(0.88) : StudioPalette.ink.opacity(0.72))
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(active ? tint : Color.clear, in: Capsule())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : AccessibilityTraits())
            }
        }
        .padding(3)
        .background(Color.white.opacity(0.07), in: Capsule())
        .overlay(Capsule().stroke(StudioPalette.stroke, lineWidth: 1))
    }
}

// MARK: - 列表行

struct StudioRow: View {
    let symbol: String
    let title: String
    var detail: String?
    var trailingText: String?
    var tint: Color = StudioPalette.accent
    var showsChevron: Bool = false
    var destructive: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(destructive ? StudioPalette.danger : tint)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(destructive ? StudioPalette.danger : StudioPalette.ink.opacity(0.94))
                    if let detail {
                        Text(detail)
                            .font(.system(size: 10))
                            .foregroundStyle(StudioPalette.inkTertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if let trailingText {
                    Text(trailingText)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(StudioPalette.inkSecondary)
                }
                if showsChevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(StudioPalette.inkTertiary)
                }
            }
            .frame(minHeight: detail == nil ? StudioMetrics.hitHeight : 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct StudioToggleRow: View {
    let symbol: String
    let title: String
    var detail: String?
    @Binding var isOn: Bool
    var tint: Color = StudioPalette.accent

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(isOn ? tint : StudioPalette.ink.opacity(0.50))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(StudioPalette.ink.opacity(0.94))
                if let detail {
                    Text(detail)
                        .font(.system(size: 10))
                        .foregroundStyle(StudioPalette.inkTertiary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            StudioSwitch(isOn: isOn, tint: tint)
        }
        .frame(minHeight: StudioMetrics.hitHeight)
        // 整行可点；不给 Toggle 自己加手势，避免一次点击被判两次。
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeOut(duration: 0.16)) { isOn.toggle() }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(isOn ? .isSelected : AccessibilityTraits())
    }
}

struct StudioValueRow: View {
    let title: String
    let value: String
    var tint: Color = StudioPalette.inkSecondary

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(StudioPalette.inkSecondary)
            Spacer(minLength: 12)
            Text(value)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(tint)
                .multilineTextAlignment(.trailing)
        }
        .frame(minHeight: 34)
    }
}

struct StudioDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.06))
            .frame(height: 0.5)
            .padding(.leading, 50)
    }
}

// MARK: - 滑杆

struct StudioSliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var format: String = "%.2f"
    var tint: Color = StudioPalette.accent
    var symbol: String?
    /// 把显示值换算成自定义文本（例如百分比）。
    var valueText: ((Double) -> String)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tint)
                }
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(StudioPalette.ink.opacity(0.88))
                Spacer(minLength: 8)
                Text(valueText?(value) ?? String(format: format, value))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(StudioPalette.inkSecondary)
                    .frame(minWidth: 44, alignment: .trailing)
            }
            Slider(value: $value, in: range)
                .tint(tint)
        }
        .padding(.vertical, 5)
    }
}

// MARK: - 调色色板

struct StudioSwatchRow: View {
    let title: String
    let colors: [(name: String, color: SIMD4<Float>)]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(StudioPalette.inkSecondary)
            HStack(spacing: 10) {
                ForEach(colors.indices, id: \.self) { index in
                    let item = colors[index]
                    HStack(spacing: 5) {
                        Circle()
                            .fill(Color(simd4: item.color))
                            .frame(width: 16, height: 16)
                            .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 0.5))
                        Text(item.name)
                            .font(.system(size: 10))
                            .foregroundStyle(StudioPalette.inkTertiary)
                    }
                }
            }
        }
    }
}

// MARK: - 提示条

struct StudioToast: View {
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(StudioPalette.accent)
            Text(text)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(StudioPalette.ink)
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .studioCapsule()
        .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
    }
}
