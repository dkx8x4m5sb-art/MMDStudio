//
//  MaterialInspectorView.swift
//  MMD Studio
//
//  材质检查器：材质列表与单个材质的风格化覆盖。
//
//  材质体系分两层：画风给每类材质一套规则（在「风格工作台」里看），
//  单个材质可以在这里覆盖类型、自发光、轮廓光/高光倍率与贴图开关。
//

import SwiftUI
import simd

struct MaterialInspectorView: View {

    @ObservedObject var document: MMDModelDocument
    @Environment(\.dismiss) private var dismiss
    @State private var filter: Filter = .all

    enum Filter: String, CaseIterable, Identifiable {
        case all = "全部"
        case visible = "显示中"
        case hidden = "已隐藏"
        case noTexture = "无贴图"

        var id: String { rawValue }
    }

    private var styleAccent: Color {
        StudioPalette.accent(for: document.renderSettings.style)
    }

    private var filtered: [MMDMaterialSettings] {
        document.materialSettings.filter { settings in
            switch filter {
            case .all: return true
            case .visible: return settings.visible
            case .hidden: return !settings.visible
            case .noTexture: return !settings.useTexture
            }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                StudioPanelHeader(title: "材质",
                                  subtitle: "共 \(document.materialSettings.count) 个材质 · 当前画风「\(document.renderSettings.style.rawValue)」",
                                  onClose: { dismiss() })
                filterBar
                ScrollView {
                    LazyVStack(spacing: 10) {
                        if document.materialSettings.isEmpty {
                            StudioEmptyState(symbol: "paintpalette",
                                             title: "这个模型没有材质",
                                             detail: "PMX 材质列表为空，无法单独调整外观。")
                                .frame(height: 220)
                        } else if filtered.isEmpty {
                            Text("当前筛选下没有材质")
                                .font(.system(size: 12))
                                .foregroundStyle(StudioPalette.inkTertiary)
                                .padding(.top, 40)
                        } else {
                            ForEach(filtered) { settings in
                                NavigationLink {
                                    MaterialDetailView(document: document, index: settings.id)
                                } label: {
                                    materialRow(settings)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .padding(.bottom, 28)
                }
            }
            .preferredColorScheme(.dark)
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private var filterBar: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Filter.allCases) { item in
                        StudioChip(title: item.rawValue, isActive: filter == item, tint: styleAccent) {
                            withAnimation(.easeOut(duration: 0.15)) { filter = item }
                        }
                    }
                }
                .padding(.vertical, 1)
            }
            Button {
                document.resetMaterialSettings()
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(StudioPalette.inkSecondary)
                    .frame(width: 32, height: 32)
                    .background(StudioPalette.surface, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("恢复全部材质默认")
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 4)
    }

    private func materialRow(_ settings: MMDMaterialSettings) -> some View {
        let material = document.model.materials[settings.id]
        let materialClass = resolvedClass(material, settings)
        return HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(simd4: settings.diffuse))
                .frame(width: 34, height: 34)
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.white.opacity(0.18), lineWidth: 1))
                .opacity(settings.visible ? 1 : 0.35)
            VStack(alignment: .leading, spacing: 4) {
                Text(material.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(StudioPalette.ink.opacity(settings.visible ? 0.94 : 0.45))
                    .lineLimit(1)
                HStack(spacing: 5) {
                    StudioBadge(text: materialClass.title, tint: styleAccent)
                    if !settings.useTexture { StudioBadge(text: "无贴图") }
                    if settings.doubleSided { StudioBadge(text: "双面") }
                    if settings.emission > 0.01 {
                        StudioBadge(text: "发光", tint: StudioPalette.warning)
                    }
                    if !settings.visible {
                        StudioBadge(text: "隐藏", tint: StudioPalette.inkTertiary)
                    }
                }
            }
            Spacer(minLength: 4)
            Image(systemName: settings.visible ? "chevron.right" : "eye.slash")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(StudioPalette.inkTertiary)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 58)
        .studioGlass(radius: 16)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func resolvedClass(_ material: PMXMaterial, _ settings: MMDMaterialSettings) -> MMDMaterialClass {
        if settings.materialClassRaw > 0,
           let override = MMDMaterialClass(rawValue: settings.materialClassRaw - 1) {
            return override
        }
        return MMDMaterialClass.classify(material: material,
                                         isLining: MMDRenderer.isLiningMaterial(material))
    }
}

struct MaterialDetailView: View {

    @ObservedObject var document: MMDModelDocument
    let index: Int
    @Environment(\.dismiss) private var dismiss

    private var settings: MMDMaterialSettings { document.materialSettings[index] }
    private var material: PMXMaterial { document.model.materials[index] }
    private var accent: Color { StudioPalette.accent(for: document.renderSettings.style) }

    var body: some View {
        ScrollView {
            if document.materialSettings.indices.contains(index) {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    appearanceCard
                    styleCard
                    textureCard
                    outlineCard
                    infoCard
                    StudioActionButton(title: "恢复此材质默认值",
                                       symbol: "arrow.counterclockwise",
                                       kind: .ghost,
                                       tint: accent) {
                        document.materialSettings[index] = MMDMaterialSettings(material: material, index: index)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 30)
            } else {
                Text("材质索引无效")
                    .font(.system(size: 13))
                    .foregroundStyle(StudioPalette.inkTertiary)
                    .padding(.top, 60)
            }
        }
        .background(Color.clear)
        .preferredColorScheme(.dark)
        .navigationTitle(material.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
    }

    private var header: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(simd4: settings.diffuse))
                .frame(width: 46, height: 46)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.white.opacity(0.18), lineWidth: 1))
            VStack(alignment: .leading, spacing: 3) {
                Text(material.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(StudioPalette.ink)
                    .lineLimit(2)
                Text("\(resolvedClass.title) · \(document.renderSettings.style.rawValue) 规则")
                    .font(.system(size: 11))
                    .foregroundStyle(accent)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 2)
    }

    // MARK: 外观

    private var appearanceCard: some View {
        StudioCard {
            StudioSectionHeader(title: "外观")
            colorRow("漫反射颜色", binding: colorBinding(\.diffuse))
            StudioSliderRow(title: "不透明度", value: opacityBinding, range: 0...1,
                            tint: accent, symbol: "circle.lefthalf.filled",
                            valueText: { String(format: "%.0f%%", $0 * 100) })
            StudioToggleRow(symbol: "eye.fill", title: "显示",
                            isOn: boolBinding(\.visible), tint: accent)
            StudioToggleRow(symbol: "square.on.square", title: "双面绘制",
                            isOn: boolBinding(\.doubleSided), tint: accent)
            StudioToggleRow(symbol: "shadow", title: "投射地面阴影",
                            isOn: boolBinding(\.castsShadow), tint: accent)
        }
    }

    // MARK: 风格化覆盖

    private var styleCard: some View {
        StudioCard {
            StudioSectionHeader(title: "风格化材质",
                                subtitle: "画风给出每类材质的基础规则，这里逐材质覆盖")
            VStack(alignment: .leading, spacing: 6) {
                Text("材质类型")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(StudioPalette.inkSecondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        StudioChip(title: "自动", symbol: "wand.and.stars",
                                   isActive: settings.materialClassRaw == 0, tint: accent) {
                            document.materialSettings[index].materialClassRaw = 0
                        }
                        ForEach(MMDMaterialClass.allCases) { materialClass in
                            StudioChip(title: materialClass.title,
                                       symbol: materialClass.symbolName,
                                       isActive: settings.materialClassRaw == materialClass.rawValue + 1,
                                       tint: accent) {
                                document.materialSettings[index].materialClassRaw = materialClass.rawValue + 1
                            }
                        }
                    }
                    .padding(.vertical, 1)
                }
                Text("自动识别结果：\(autoClass.title)")
                    .font(.system(size: 10))
                    .foregroundStyle(StudioPalette.inkTertiary)
            }
            StudioSliderRow(title: "自发光", value: floatBinding(\.emission), range: 0...2,
                            tint: accent, symbol: "sun.max.fill")
            StudioSliderRow(title: "轮廓光倍率", value: floatBinding(\.rimScale), range: 0...2.5,
                            tint: accent, symbol: "sun.horizon.fill")
            StudioSliderRow(title: "高光倍率", value: floatBinding(\.specularScale), range: 0...2.5,
                            tint: accent, symbol: "sparkle")
            StudioSliderRow(title: "附加金属度", value: floatBinding(\.metalness), range: 0...1,
                            tint: accent, symbol: "shield.lefthalf.filled")
            let rule = effectiveRule
            StudioValueRow(title: "生效规则",
                           value: String(format: "%.0f 阶 · 高光 %.2f · 轮廓 %.2f · 描边 ×%.2f",
                                         rule.ramp.x, rule.shadow.w, rule.specularRim.y,
                                         rule.material.y),
                           tint: accent)
        }
    }

    // MARK: 贴图

    private var textureCard: some View {
        StudioCard {
            StudioSectionHeader(title: "贴图")
            StudioToggleRow(symbol: "photo.fill", title: "使用基础贴图",
                            detail: material.textureIndex < 0 ? "该材质没有基础贴图" : nil,
                            isOn: boolBinding(\.useTexture), tint: accent)
                .disabled(material.textureIndex < 0)
                .opacity(material.textureIndex < 0 ? 0.5 : 1)
            StudioToggleRow(symbol: "circle.lefthalf.filled", title: "使用卡通渐变",
                            detail: "MMD 标准下优先于程序色阶",
                            isOn: boolBinding(\.useToon), tint: accent)
            if material.sphereIndex >= 0 {
                VStack(alignment: .leading, spacing: 6) {
                    Text("球面贴图")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(StudioPalette.inkSecondary)
                    StudioSegmented(options: [(value: UInt8(0), title: "无"),
                                              (value: UInt8(1), title: "乘法"),
                                              (value: UInt8(2), title: "加法"),
                                              (value: UInt8(3), title: "子贴图")],
                                    selection: Binding(
                                        get: { settings.sphereMode },
                                        set: { document.materialSettings[index].sphereMode = $0 }),
                                    tint: accent)
                }
            } else {
                Text("该材质没有球面贴图。")
                    .font(.system(size: 10))
                    .foregroundStyle(StudioPalette.inkTertiary)
            }
        }
    }

    // MARK: 描边

    private var outlineCard: some View {
        StudioCard {
            StudioSectionHeader(title: "描边")
            StudioToggleRow(symbol: "pencil.and.outline", title: "启用描边",
                            isOn: boolBinding(\.hasEdge), tint: accent)
            colorRow("描边基础色", binding: colorBinding(\.edgeColor))
            StudioSliderRow(title: "宽度倍率", value: edgeSizeBinding, range: 0...5,
                            tint: accent, symbol: "pencil.tip")
            Text("画风工作台里的「贴图染色」会让描边自动混入贴图固有色，这里只需要给出基色。")
                .font(.system(size: 10))
                .foregroundStyle(StudioPalette.inkTertiary)
        }
    }

    // MARK: 信息

    private var infoCard: some View {
        StudioCard {
            StudioSectionHeader(title: "材质信息")
            StudioValueRow(title: "英文名", value: material.nameEn.isEmpty ? "—" : material.nameEn)
            StudioValueRow(title: "基础贴图索引", value: material.textureIndex >= 0 ? "\(material.textureIndex)" : "无")
            StudioValueRow(title: "球面模式", value: "\(material.sphereMode)")
            StudioValueRow(title: "绘制标志", value: String(format: "0x%02X", UInt32(material.drawFlags)))
            StudioValueRow(title: "面索引数", value: "\(material.indexCount)")
            if !material.memo.isEmpty {
                StudioValueRow(title: "备注", value: material.memo)
            }
        }
    }

    // MARK: 工具

    private func colorRow(_ title: String, binding: Binding<Color>) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(StudioPalette.ink.opacity(0.9))
            Spacer()
            ColorPicker(title, selection: binding, supportsOpacity: false)
                .labelsHidden()
        }
        .frame(minHeight: 40)
    }

    private var resolvedClass: MMDMaterialClass {
        if settings.materialClassRaw > 0,
           let override = MMDMaterialClass(rawValue: settings.materialClassRaw - 1) {
            return override
        }
        return autoClass
    }

    private var autoClass: MMDMaterialClass {
        MMDMaterialClass.classify(material: material,
                                  isLining: MMDRenderer.isLiningMaterial(material))
    }

    private var effectiveRule: MMDResolvedMaterialRule {
        MMDStyleResolver.resolve(style: document.renderSettings.style,
                                 renderSettings: document.renderSettings,
                                 materialClass: resolvedClass,
                                 settings: settings)
    }

    private func colorBinding(_ keyPath: WritableKeyPath<MMDMaterialSettings, SIMD4<Float>>) -> Binding<Color> {
        Binding(
            get: {
                guard document.materialSettings.indices.contains(index) else { return .white }
                return Color(simd4: document.materialSettings[index][keyPath: keyPath])
            },
            set: { value in
                guard document.materialSettings.indices.contains(index) else { return }
                document.materialSettings[index][keyPath: keyPath] = value.simd4
            }
        )
    }

    private func boolBinding(_ keyPath: WritableKeyPath<MMDMaterialSettings, Bool>) -> Binding<Bool> {
        Binding(
            get: {
                guard document.materialSettings.indices.contains(index) else { return false }
                return document.materialSettings[index][keyPath: keyPath]
            },
            set: { value in
                guard document.materialSettings.indices.contains(index) else { return }
                document.materialSettings[index][keyPath: keyPath] = value
            }
        )
    }

    private func floatBinding(_ keyPath: WritableKeyPath<MMDMaterialSettings, Float>) -> Binding<Double> {
        Binding(
            get: {
                guard document.materialSettings.indices.contains(index) else { return 0 }
                return Double(document.materialSettings[index][keyPath: keyPath])
            },
            set: { value in
                guard document.materialSettings.indices.contains(index) else { return }
                document.materialSettings[index][keyPath: keyPath] = Float(value)
            }
        )
    }

    private var opacityBinding: Binding<Double> {
        Binding(
            get: {
                guard document.materialSettings.indices.contains(index) else { return 1 }
                return Double(document.materialSettings[index].diffuse.w)
            },
            set: { value in
                guard document.materialSettings.indices.contains(index) else { return }
                document.materialSettings[index].diffuse.w = Float(value)
            }
        )
    }

    private var edgeSizeBinding: Binding<Double> {
        Binding(
            get: {
                guard document.materialSettings.indices.contains(index) else { return 1 }
                return Double(document.materialSettings[index].edgeSize)
            },
            set: { value in
                guard document.materialSettings.indices.contains(index) else { return }
                document.materialSettings[index].edgeSize = Float(value)
            }
        )
    }
}
