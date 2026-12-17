//
//  StyleStudioView.swift
//  MMD Studio
//
//  画风工作台：逐项调校当前画风的光效、材质体系、后期与描边。
//
//  五个预设（MMD 标准 / 原神 / 星穹铁道 / 绝区零 / 写实）各自带一份
//  `MMDStyleProfile`，这里把它展开成可读、可调的控件。切回画风时
//  `applyStyleDefaults` 会重新写入预设值。
//

import SwiftUI
import simd

struct StyleStudioView: View {

    @ObservedObject var document: MMDModelDocument
    @Environment(\.dismiss) private var dismiss
    @State private var detent: PresentationDetent = .fraction(0.72)

    private var style: MMDRenderStyle { document.renderSettings.style }
    private var profile: MMDStyleProfile { style.profile }
    private var accent: Color { StudioPalette.accent(for: style) }

    var body: some View {
        VStack(spacing: 0) {
            StudioPanelHeader(title: "\(style.rawValue) · 风格工作台",
                              subtitle: profile.tagline,
                              onClose: { dismiss() })
                .padding(.top, 12)
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.5)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    stylePicker
                    lightingSection
                    materialSection
                    postSection
                    outlineSection
                    backdropSection
                    StudioActionButton(title: "恢复「\(style.rawValue)」预设",
                                       symbol: "arrow.counterclockwise",
                                       kind: .ghost,
                                       tint: accent) {
                        document.renderSettings.applyStyleDefaults(style)
                    }
                    .padding(.top, 2)
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 30)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .preferredColorScheme(.dark)
        // 和检查器同一规则：默认七成高，只有顶部横条能拉成全屏，
        // 内容区拖动只滚列表。
        .presentationDetents([.fraction(0.72), .large], selection: $detent)
        .presentationContentInteraction(.scrolls)
        .presentationBackground(.ultraThinMaterial)
        .presentationCornerRadius(24)
        .presentationDragIndicator(.visible)
        .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.72)))
        .onAppear { document.canvasLift = 0.30 }
        .onDisappear { document.canvasLift = 0 }
    }

    // MARK: - 画风切换

    private var stylePicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(MMDRenderStyle.allCases) { option in
                    StudioChip(title: option.rawValue,
                               symbol: styleSymbol(option),
                               isActive: option == style,
                               tint: StudioPalette.accent(for: option)) {
                        document.renderSettings.applyStyleDefaults(option)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - 光效

    private var lightingSection: some View {
        StudioCard {
            StudioSectionHeader(title: "光效", subtitle: "主光、轮廓光与材质响应")
            StudioSwatchRow(title: "光色构成", colors: [
                (name: "主光", color: profile.keyColor),
                (name: "补光", color: profile.fillColor),
                (name: "主轮廓", color: profile.rimTint),
                (name: "副轮廓", color: profile.secondRimTint),
            ])
            lightDirectionRow
            VStack(spacing: 0) {
                StudioSliderRow(title: "主光强度", value: floatSetting(\.lightIntensity), range: 0.3...1.8,
                                tint: accent, symbol: "sun.max.fill")
                StudioSliderRow(title: "轮廓光强度", value: floatSetting(\.toonRim), range: 0...0.9,
                                tint: accent, symbol: "sun.horizon.fill")
                StudioSliderRow(title: "轮廓光指数", value: floatSetting(\.tuning.rimPower), range: 1.0...4.5,
                                tint: accent, symbol: "circle.dotted")
                StudioSliderRow(title: "高光强度", value: floatSetting(\.specularStrength), range: 0...1.6,
                                tint: accent, symbol: "sparkle")
                StudioSliderRow(title: "高光阈值", value: floatSetting(\.tuning.specularThreshold), range: 0.10...0.90,
                                tint: accent, symbol: "circle.lefthalf.filled")
                StudioSliderRow(title: "高光指数倍率", value: floatSetting(\.tuning.specularPowerScale), range: 0.4...3.0,
                                tint: accent, symbol: "wand.and.rays")
            }
            VStack(spacing: 0) {
                StudioSliderRow(title: "头发双段高光", value: floatSetting(\.tuning.hairHighlight), range: 0...1,
                                tint: accent, symbol: "wind")
                StudioSliderRow(title: "次表面透光", value: floatSetting(\.skinScatter), range: 0...1,
                                tint: accent, symbol: "drop.fill")
                StudioSliderRow(title: "环境光", value: floatSetting(\.lightAmbient), range: 0.1...0.9,
                                tint: accent, symbol: "circle.fill")
                StudioSliderRow(title: "补光", value: floatSetting(\.lightFill), range: 0...0.8,
                                tint: accent, symbol: "lightbulb.fill")
                StudioSliderRow(title: "环绕散射", value: floatSetting(\.worldScattering), range: 0...0.6,
                                tint: accent, symbol: "aqi.medium")
            }
        }
    }

    private var lightDirectionRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("主光方向")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(StudioPalette.inkSecondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Self.lightDirections.indices, id: \.self) { index in
                        let item = Self.lightDirections[index]
                        StudioChip(title: item.name,
                                   symbol: "arrow.up.right",
                                   isActive: isCurrentSunDirection(item.direction),
                                   tint: accent) {
                            setSunDirection(item.direction)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 材质体系

    private var materialSection: some View {
        StudioCard {
            StudioSectionHeader(title: "材质体系",
                                subtitle: "按材质大类分配的色阶、高光、轮廓光与描边规则")
            VStack(spacing: 0) {
                ForEach(MMDMaterialClass.allCases) { materialClass in
                    classRow(materialClass)
                    if materialClass != MMDMaterialClass.allCases.last {
                        StudioDivider()
                    }
                }
            }
            Text("单个材质的覆盖（类型、自发光、轮廓光与高光倍率）在「材质」面板里调整。")
                .font(.system(size: 10))
                .foregroundStyle(StudioPalette.inkTertiary)
            StudioSliderRow(title: "阴影提亮", value: floatSetting(\.toonShadowLift), range: 0...1,
                            tint: accent, symbol: "square.bottomhalf.filled")
            StudioSliderRow(title: "交界柔和度", value: floatSetting(\.toonSoftness), range: 0...0.45,
                            tint: accent, symbol: "blur")
            shadowStrengthRow
        }
    }

    private func classRow(_ materialClass: MMDMaterialClass) -> some View {
        let rule = profile.rule(for: materialClass)
        let steps = rule.rampSteps > 0 ? Int(rule.rampSteps) : Int(style.toonSteps)
        var parts: [String] = []
        if style == .realistic {
            parts.append("连续光照")
        } else {
            parts.append("\(steps) 阶")
        }
        if rule.specularGain != 1 { parts.append(String(format: "高光×%.2f", rule.specularGain)) }
        if rule.rimGain != 1 { parts.append(String(format: "轮廓×%.2f", rule.rimGain)) }
        if rule.metalness > 0 { parts.append(String(format: "金属%.0f%%", rule.metalness * 100)) }
        if rule.subsurface > 0 { parts.append("透光") }
        if rule.emission > 0 { parts.append("自发光") }
        if rule.outlineScale != 1 { parts.append(String(format: "描边×%.2f", rule.outlineScale)) }
        return HStack(spacing: 10) {
            Image(systemName: materialClass.symbolName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 22)
            Text(materialClass.title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(StudioPalette.ink.opacity(0.9))
                .frame(width: 34, alignment: .leading)
            Text(parts.joined(separator: " · "))
                .font(.system(size: 10))
                .foregroundStyle(StudioPalette.inkTertiary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 34)
    }

    private var shadowStrengthRow: some View {
        StudioSliderRow(title: "阴影染色强度",
                        value: Binding(
                            get: { Double(document.renderSettings.toonShadowTint.w) },
                            set: { document.renderSettings.toonShadowTint.w = Float($0) }),
                        range: 0...1, tint: accent, symbol: "circle.righthalf.filled",
                        valueText: { String(format: "%.0f%%", $0 * 100) })
    }

    // MARK: - 后期

    private var postSection: some View {
        StudioCard {
            StudioSectionHeader(title: "后期与调色", subtitle: "色调映射、泛光与画面质感")
            StudioSegmented(options: [
                (value: Float(0), title: "线性"),
                (value: Float(1), title: "柔和"),
                (value: Float(2), title: "电影"),
                (value: Float(3), title: "高反差"),
            ], selection: setting(\.tuning.toneCurve), tint: accent)
            StudioSliderRow(title: "曝光", value: floatSetting(\.exposure), range: 0.6...1.6,
                            tint: accent, symbol: "camera.aperture")
            StudioSliderRow(title: "对比度", value: floatSetting(\.contrast), range: 0.70...1.50,
                            tint: accent, symbol: "circle.lefthalf.striped.horizontal")
            StudioSliderRow(title: "饱和度", value: floatSetting(\.saturation), range: 0.5...1.8,
                            tint: accent, symbol: "paintpalette.fill")
            StudioSliderRow(title: "泛光", value: floatSetting(\.bloom), range: 0...1.0,
                            tint: accent, symbol: "sparkles")
            StudioSliderRow(title: "泛光阈值", value: floatSetting(\.tuning.bloomThreshold), range: 0.40...1.0,
                            tint: accent, symbol: "sun.max")
            StudioSliderRow(title: "高光染色", value: floatSetting(\.tuning.highlightTint), range: 0...0.4,
                            tint: accent, symbol: "paintbrush.fill")
            StudioSliderRow(title: "暗角", value: floatSetting(\.vignette), range: 0...0.8,
                            tint: accent, symbol: "circle.dashed")
        }
    }

    // MARK: - 描边

    private var outlineSection: some View {
        StudioCard {
            StudioSectionHeader(title: "描边", subtitle: "外壳式屏幕空间描边，支持随贴图染色")
            StudioSliderRow(title: "描边宽度", value: floatSetting(\.outlineWidth), range: 0.4...6.0,
                            tint: accent, symbol: "pencil.tip", format: "%.1f px")
            StudioSliderRow(title: "贴图染色", value: floatSetting(\.tuning.outlineColorStrength), range: 0...1,
                            tint: accent, symbol: "eyedropper")
            StudioSliderRow(title: "描边不透明度", value: floatSetting(\.tuning.outlineOpacity), range: 0.2...1,
                            tint: accent, symbol: "circle.lefthalf.filled",
                            valueText: { String(format: "%.0f%%", $0 * 100) })
            StudioToggleRow(symbol: "pencil.and.outline", title: "启用描边",
                            isOn: setting(\.edgesEnabled), tint: accent)
        }
    }

    // MARK: - 背景

    private var backdropSection: some View {
        StudioCard {
            StudioSectionHeader(title: "摄影棚背景", subtitle: "每个画风自带的天光与光晕")
            StudioToggleRow(symbol: "photo.fill", title: "背景跟随画风",
                            detail: "关闭后使用「场景与背景」里的自定义背景色",
                            isOn: setting(\.tuning.followStyleBackdrop), tint: accent)
            StudioSwatchRow(title: "背景构成", colors: [
                (name: "顶部", color: profile.backdropTop),
                (name: "底部", color: profile.backdropBottom),
                (name: "光晕", color: profile.backdropGlow),
            ])
            StudioSliderRow(title: "中心光晕", value: floatSetting(\.tuning.backdropGlow), range: 0...1,
                            tint: accent, symbol: "sun.haze.fill")
            StudioSliderRow(title: "背景暗角", value: floatSetting(\.tuning.backdropVignette), range: 0...1,
                            tint: accent, symbol: "circle.dotted")
        }
    }

    // MARK: - 工具

    private func floatSetting(_ keyPath: WritableKeyPath<MMDRenderSettings, Float>) -> Binding<Double> {
        Binding(
            get: { Double(document.renderSettings[keyPath: keyPath]) },
            set: { document.renderSettings[keyPath: keyPath] = Float($0) }
        )
    }

    private func setting<T>(_ keyPath: WritableKeyPath<MMDRenderSettings, T>) -> Binding<T> {
        Binding(
            get: { document.renderSettings[keyPath: keyPath] },
            set: { document.renderSettings[keyPath: keyPath] = $0 }
        )
    }

    private func styleSymbol(_ style: MMDRenderStyle) -> String {
        switch style {
        case .mmd: return "circle.hexagongrid.fill"
        case .genshin: return "sparkles"
        case .starRail: return "star.fill"
        case .zenless: return "bolt.fill"
        case .realistic: return "camera.aperture"
        }
    }

    private static let lightDirections: [(name: String, direction: SIMD3<Float>)] = [
        ("正面", SIMD3<Float>(0.10, 0.45, 0.88)),
        ("左前", SIMD3<Float>(0.46, 0.72, 0.52)),
        ("侧光", SIMD3<Float>(0.85, 0.42, 0.22)),
        ("侧逆", SIMD3<Float>(0.52, 0.58, -0.58)),
        ("逆光", SIMD3<Float>(-0.15, 0.50, -0.85)),
        ("顶光", SIMD3<Float>(0.15, 0.95, 0.18)),
    ]

    private func isCurrentSunDirection(_ direction: SIMD3<Float>) -> Bool {
        guard let sun = document.renderSettings.lights.first(where: { $0.kind == .sun }) else {
            return false
        }
        let normalized = simd_length(sun.direction) > 0.0001
            ? simd_normalize(sun.direction)
            : SIMD3<Float>(0.4, 0.8, 0.5)
        return simd_distance(normalized, simd_normalize(direction)) < 0.06
    }

    private func setSunDirection(_ direction: SIMD3<Float>) {
        guard let index = document.renderSettings.lights.firstIndex(where: { $0.kind == .sun }) else {
            return
        }
        document.renderSettings.lights[index].direction = simd_normalize(direction)
    }
}
