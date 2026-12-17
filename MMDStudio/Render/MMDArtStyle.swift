//
//  MMDArtStyle.swift
//  MMD Studio
//
//  米哈游各款游戏画风的光效、材质规则与风格预设目录。
//
//  画风不只是一组滑杆：每个预设自带主/补光色温、赛璐璐色阶、
//  轮廓光模型、高光阈值、次表面透光、描边染色、背景光氛与
//  每类材质的响应规则。着色器按 `MMDRenderStyle` 分支执行不同
//  的光照模型，这里提供它们需要的全部参数。
//

import Foundation
import simd

// MARK: - 材质分类

/// 风格化材质体系里的材质大类。
///
/// PMX 没有材质类型字段，作者写的材质名是唯一信号。分类决定
/// 皮肤是否透光、头发是否出双段高光、金属是否吃强反射，以及
/// 描边粗细与阴影软硬。
enum MMDMaterialClass: Int, CaseIterable, Identifiable {
    case general = 0
    case skin
    case hair
    case cloth
    case leather
    case metal
    case eye
    case emissive

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .general: return "常规"
        case .skin: return "皮肤"
        case .hair: return "头发"
        case .cloth: return "布料"
        case .leather: return "皮革"
        case .metal: return "金属"
        case .eye: return "瞳孔"
        case .emissive: return "发光"
        }
    }

    var symbolName: String {
        switch self {
        case .general: return "cube"
        case .skin: return "hand.raised.fill"
        case .hair: return "wind"
        case .cloth: return "tshirt.fill"
        case .leather: return "bag.fill"
        case .metal: return "shield.lefthalf.filled"
        case .eye: return "eye.fill"
        case .emissive: return "sparkles"
        }
    }

    /// 把材质名映射到材质大类。关键词覆盖日文、中文和英文
    /// 三种常见导出命名；顺序按辨识度从高到低排。
    static func classify(material: PMXMaterial, isLining: Bool = false) -> MMDMaterialClass {
        let name = (material.name + " " + material.nameEn).lowercased()
        if !name.trimmingCharacters(in: .whitespaces).isEmpty {
            if contains(name, keywords: ["瞳孔", "瞳", "目", "眼", "iris", "eye", "白目", "ハイライト", "highlight"]) {
                return .eye
            }
            if contains(name, keywords: ["髪", "发", "髮", "hair", "刘海", "后发", "呆毛", "鬓", "アホ毛"]) {
                return .hair
            }
            if contains(name, keywords: ["発光", "发光", "emissive", "glow", "エフェクト", "effect",
                                         "魔法", "光輪", "光环", "オーラ", "aura", "炎", "flame"]) {
                return .emissive
            }
            if contains(name, keywords: ["肌", "skin", "顔", "脸", "face", "body", "体", "腕",
                                         "脚", "足", "手", "腿", "胸", "乳", "お肌"]) {
                return .skin
            }
            if contains(name, keywords: ["金属", "金属", "metal", "刀", "剣", "剑", "鎧", "armor",
                                         "belt", "バックル", "飾", "饰", "鈴", "铃", "chain",
                                         "鎖", "锁", "装飾", "buckle"]) {
                return .metal
            }
            if contains(name, keywords: ["皮革", "皮革", "革", "leather", "靴", "鞋", "shoe", "boot",
                                         "ベルト"]) {
                return .leather
            }
            if isLining || contains(name, keywords: ["布", "服", "cloth", "fabric", "skirt", "裙",
                                                      "袖", "sleeve", "dress", "coat", "マント",
                                                      "cape", "リボン", "ribbon", "襟", "collar",
                                                      "袜", "靴下", "sock", "带", "帯"]) {
                return .cloth
            }
        }
        if isLining { return .cloth }
        return .general
    }

    private static func contains(_ name: String, keywords: [String]) -> Bool {
        keywords.contains { name.contains($0) }
    }
}

// MARK: - 单类材质的风格规则

/// 某个画风下，单类材质的响应规则。1 表示跟随画风默认值，
/// 其余按倍率或偏移叠加。
struct MMDMaterialClassRule {
    var rampSteps: Float = 0
    var softnessScale: Float = 1
    var shadowLiftOffset: Float = 0
    var shadowTint: SIMD4<Float>?
    var specularGain: Float = 1
    var specularPowerScale: Float = 1
    var rimGain: Float = 1
    var rimPowerScale: Float = 1
    var subsurface: Float = 0
    var metalness: Float = 0
    var outlineScale: Float = 1
    var emission: Float = 0
    var ambientGain: Float = 1
    var fuzz: Float = 0

    init(rampSteps: Float = 0,
         softnessScale: Float = 1,
         shadowLiftOffset: Float = 0,
         shadowTint: SIMD4<Float>? = nil,
         specularGain: Float = 1,
         specularPowerScale: Float = 1,
         rimGain: Float = 1,
         rimPowerScale: Float = 1,
         subsurface: Float = 0,
         metalness: Float = 0,
         outlineScale: Float = 1,
         emission: Float = 0,
         ambientGain: Float = 1,
         fuzz: Float = 0) {
        self.rampSteps = rampSteps
        self.softnessScale = softnessScale
        self.shadowLiftOffset = shadowLiftOffset
        self.shadowTint = shadowTint
        self.specularGain = specularGain
        self.specularPowerScale = specularPowerScale
        self.rimGain = rimGain
        self.rimPowerScale = rimPowerScale
        self.subsurface = subsurface
        self.metalness = metalness
        self.outlineScale = outlineScale
        self.emission = emission
        self.ambientGain = ambientGain
        self.fuzz = fuzz
    }
}

/// 交给 GPU 的最终材质规则，布局与 `MaterialUniforms` 里的
/// 四个 `style*` float4 一一对应。
struct MMDResolvedMaterialRule {
    /// x 阶数，y 柔和度，z 阴影提亮，w 阴影染色强度
    var ramp = SIMD4<Float>(2, 0.2, 0.66, 0.6)
    /// rgb 阴影色，a 高光增益
    var shadow = SIMD4<Float>(0.6, 0.57, 0.66, 1)
    /// x 高光指数缩放，y 轮廓光增益，z 轮廓光指数缩放，w 透光增益
    var specularRim = SIMD4<Float>(1, 1, 1, 0)
    /// x 金属度，y 描边倍率，z 自发光，w 材质类别
    var material = SIMD4<Float>(0, 1, 0, 0)
}

// MARK: - 风格调校

/// 画风特有的调校项。用户可在风格工作台里逐项覆盖。
struct MMDStyleTuning: Equatable {
    /// 轮廓光指数：越大边缘光越窄越锐。
    var rimPower: Float = 2.2
    /// 阶梯高光的阈值（0–1）。
    var specularThreshold: Float = 0.42
    /// 高光指数倍率。
    var specularPowerScale: Float = 1.0
    /// 次表面透光强度。
    var subsurface: Float = 0.30
    /// 头发双段高光强度。
    var hairHighlight: Float = 0.20
    /// 泛光起始阈值。
    var bloomThreshold: Float = 0.68
    /// 色调映射：0 线性，1 柔和，2 电影 ACES，3 高反差错觉。
    var toneCurve: Float = 0
    /// 高光染色强度。
    var highlightTint: Float = 0
    /// 描边随贴图染色的比例。
    var outlineColorStrength: Float = 0
    /// 描边不透明度。
    var outlineOpacity: Float = 1
    /// 背景中心光晕强度。
    var backdropGlow: Float = 0.55
    /// 背景暗角。
    var backdropVignette: Float = 0.38
    /// 背景是否跟随画风。关掉后使用场景编辑器里的自定义背景色。
    var followStyleBackdrop: Bool = true
}

// MARK: - 风格档案

/// 一套画风的完整美术档案。
struct MMDStyleProfile {
    let tagline: String
    let features: [String]

    // 光照
    let keyColor: SIMD4<Float>
    let keyIntensity: Float
    let keyDirection: SIMD3<Float>
    let fillColor: SIMD4<Float>
    let fillIntensity: Float
    let ambientColor: SIMD4<Float>
    let ambientIntensity: Float
    let skyColor: SIMD4<Float>
    let groundColor: SIMD4<Float>
    let worldScattering: Float
    let worldIntensity: Float
    let shadowTint: SIMD4<Float>
    let rimTint: SIMD4<Float>
    let secondRimTint: SIMD4<Float>

    // 赛璐璐与高光
    let toonSoftness: Float
    let shadowLift: Float
    let rimStrength: Float
    let specularStrength: Float
    let skinScatter: Float
    let outlineWidth: Float
    let exposure: Float
    let contrast: Float
    let saturation: Float
    let bloom: Float
    let vignette: Float
    let lightAmbient: Float
    let lightFill: Float
    let lightRim: Float

    // 背景
    let backdropTop: SIMD4<Float>
    let backdropBottom: SIMD4<Float>
    let backdropGlow: SIMD4<Float>

    // 调校默认值与材质规则
    let tuning: MMDStyleTuning
    let classRules: [MMDClassRuleEntry]

    func rule(for materialClass: MMDMaterialClass) -> MMDMaterialClassRule {
        classRules.first(where: { $0.materialClass == materialClass })?.rule ?? MMDMaterialClassRule()
    }
}

struct MMDClassRuleEntry {
    let materialClass: MMDMaterialClass
    let rule: MMDMaterialClassRule
}

// MARK: - 预设目录

extension MMDRenderStyle {

    /// 该画风的完整美术档案。
    var profile: MMDStyleProfile {
        switch self {
        case .mmd: return MMDStyleCatalog.mmd
        case .genshin: return MMDStyleCatalog.genshin
        case .starRail: return MMDStyleCatalog.starRail
        case .zenless: return MMDStyleCatalog.zenless
        case .realistic: return MMDStyleCatalog.realistic
        }
    }

    /// 把画风默认值写进渲染设置。切换预设时调用一次，
    /// 之后所有滑杆都可以在此基础上继续覆盖。
    func applyDefaults(to settings: inout MMDRenderSettings) {
        let p = profile
        settings.style = self
        settings.toonSoftness = p.toonSoftness
        settings.toonShadowLift = p.shadowLift
        settings.toonRim = p.rimStrength
        settings.toonShadowTint = p.shadowTint
        settings.contrast = p.contrast
        settings.saturation = p.saturation
        settings.exposure = p.exposure
        settings.bloom = p.bloom
        settings.vignette = p.vignette
        settings.outlineWidth = p.outlineWidth
        settings.specularStrength = p.specularStrength
        settings.skinScatter = p.skinScatter
        settings.lightIntensity = p.keyIntensity
        settings.lightAmbient = p.lightAmbient
        settings.lightFill = p.lightFill
        settings.lightRim = p.lightRim
        settings.worldScattering = p.worldScattering
        settings.worldIntensity = p.worldIntensity
        settings.worldSkyColor = p.skyColor
        settings.worldGroundColor = p.groundColor
        settings.tuning = p.tuning
        settings.renderMode = self == .realistic ? .realistic : .toon
        // 默认的三盏灯跟着画风换色温与方向；用户额外添加的灯不动。
        if let index = settings.lights.firstIndex(where: { $0.kind == .sun }) {
            settings.lights[index].color = p.keyColor
            settings.lights[index].intensity = p.keyIntensity
            settings.lights[index].direction = p.keyDirection
        }
        if let index = settings.lights.firstIndex(where: { $0.kind == .point }) {
            settings.lights[index].color = p.fillColor
            settings.lights[index].intensity = p.fillIntensity
        }
        if let index = settings.lights.firstIndex(where: { $0.kind == .ambient }) {
            settings.lights[index].color = p.ambientColor
            settings.lights[index].intensity = p.ambientIntensity
        }
    }
}

enum MMDStyleCatalog {

    // MARK: MMD 标准

    static let mmd = MMDStyleProfile(
        tagline: "保留原始 MMD 观感的基准",
        features: ["原版渐变贴图优先", "球面贴图直通", "克制模糊描边"],
        keyColor: SIMD4<Float>(1, 1, 1, 1),
        keyIntensity: 1.0,
        keyDirection: SIMD3<Float>(0.40, 0.80, 0.50),
        fillColor: SIMD4<Float>(0.55, 0.70, 1.0, 1),
        fillIntensity: 0.30,
        ambientColor: SIMD4<Float>(0.40, 0.40, 0.45, 1),
        ambientIntensity: 0.42,
        skyColor: SIMD4<Float>(0.48, 0.62, 0.82, 1),
        groundColor: SIMD4<Float>(0.18, 0.14, 0.12, 1),
        worldScattering: 0.18,
        worldIntensity: 0.30,
        shadowTint: SIMD4<Float>(0.60, 0.57, 0.66, 0.60),
        rimTint: SIMD4<Float>(1.00, 0.96, 0.92, 0.65),
        secondRimTint: SIMD4<Float>(0.65, 0.72, 0.85, 0.10),
        toonSoftness: 0.20,
        shadowLift: 0.68,
        rimStrength: 0.18,
        specularStrength: 0.55,
        skinScatter: 0.15,
        outlineWidth: 2.6,
        exposure: 1.0,
        contrast: 1.0,
        saturation: 1.0,
        bloom: 0.02,
        vignette: 0.05,
        lightAmbient: 0.42,
        lightFill: 0.30,
        lightRim: 0.18,
        backdropTop: SIMD4<Float>(0.30, 0.33, 0.40, 1),
        backdropBottom: SIMD4<Float>(0.10, 0.11, 0.15, 1),
        backdropGlow: SIMD4<Float>(0.30, 0.46, 0.62, 1),
        tuning: MMDStyleTuning(rimPower: 2.4, specularThreshold: 0.40,
                               specularPowerScale: 1.15, subsurface: 0.15,
                               hairHighlight: 0.10, bloomThreshold: 0.78,
                               toneCurve: 0, highlightTint: 0,
                               outlineColorStrength: 0.0, outlineOpacity: 1,
                               backdropGlow: 0.55, backdropVignette: 0.38),
        classRules: [
            MMDClassRuleEntry(materialClass: .skin, rule: MMDMaterialClassRule(
                softnessScale: 1.1, shadowLiftOffset: 0.02, specularGain: 0.6, rimGain: 0.7,
                subsurface: 1.0, outlineScale: 0.85)),
            MMDClassRuleEntry(materialClass: .hair, rule: MMDMaterialClassRule(
                specularGain: 1.15, rimGain: 1.1, outlineScale: 1.0)),
            MMDClassRuleEntry(materialClass: .metal, rule: MMDMaterialClassRule(
                specularGain: 1.35, rimGain: 1.2, metalness: 0.35, outlineScale: 1.0)),
            MMDClassRuleEntry(materialClass: .eye, rule: MMDMaterialClassRule(
                specularGain: 1.4, outlineScale: 0.75, ambientGain: 1.1)),
        ])

    // MARK: 原神

    static let genshin = MMDStyleProfile(
        tagline: "明亮通透的赛璐璐，暖影冷光",
        features: ["三段暖影色阶", "受光侧暖白轮廓光", "贴图染色描边", "皮肤次表面透光"],
        keyColor: SIMD4<Float>(1.00, 0.965, 0.90, 1),
        keyIntensity: 1.05,
        keyDirection: SIMD3<Float>(0.46, 0.72, 0.52),
        fillColor: SIMD4<Float>(0.62, 0.76, 1.0, 1),
        fillIntensity: 0.42,
        ambientColor: SIMD4<Float>(0.55, 0.58, 0.66, 1),
        ambientIntensity: 0.58,
        skyColor: SIMD4<Float>(0.62, 0.76, 0.95, 1),
        groundColor: SIMD4<Float>(0.36, 0.30, 0.26, 1),
        worldScattering: 0.24,
        worldIntensity: 0.42,
        shadowTint: SIMD4<Float>(0.62, 0.48, 0.52, 0.66),
        rimTint: SIMD4<Float>(1.00, 0.90, 0.78, 0.0),
        secondRimTint: SIMD4<Float>(0.66, 0.80, 1.00, 0.78),
        toonSoftness: 0.28,
        shadowLift: 0.74,
        rimStrength: 0.34,
        specularStrength: 0.58,
        skinScatter: 0.48,
        outlineWidth: 2.8,
        exposure: 1.06,
        contrast: 1.02,
        saturation: 1.14,
        bloom: 0.14,
        vignette: 0.04,
        lightAmbient: 0.58,
        lightFill: 0.42,
        lightRim: 0.34,
        backdropTop: SIMD4<Float>(0.46, 0.60, 0.76, 1),
        backdropBottom: SIMD4<Float>(0.16, 0.24, 0.36, 1),
        backdropGlow: SIMD4<Float>(0.98, 0.82, 0.60, 1),
        tuning: MMDStyleTuning(rimPower: 2.0, specularThreshold: 0.38,
                               specularPowerScale: 1.10, subsurface: 0.48,
                               hairHighlight: 0.38, bloomThreshold: 0.70,
                               toneCurve: 1, highlightTint: 0.12,
                               outlineColorStrength: 0.72, outlineOpacity: 1,
                               backdropGlow: 0.70, backdropVignette: 0.26),
        classRules: [
            MMDClassRuleEntry(materialClass: .skin, rule: MMDMaterialClassRule(
                softnessScale: 1.15, shadowLiftOffset: 0.08,
                shadowTint: SIMD4<Float>(0.66, 0.46, 0.46, 0.62),
                specularGain: 0.55, rimGain: 0.75, subsurface: 1.0, outlineScale: 0.82)),
            MMDClassRuleEntry(materialClass: .hair, rule: MMDMaterialClassRule(
                specularGain: 1.25, rimGain: 1.15, rimPowerScale: 0.85, outlineScale: 1.05)),
            MMDClassRuleEntry(materialClass: .cloth, rule: MMDMaterialClassRule(
                softnessScale: 1.10, specularGain: 0.60, rimGain: 1.05)),
            MMDClassRuleEntry(materialClass: .leather, rule: MMDMaterialClassRule(
                specularGain: 1.20, rimGain: 1.10, outlineScale: 1.10)),
            MMDClassRuleEntry(materialClass: .metal, rule: MMDMaterialClassRule(
                specularGain: 1.80, specularPowerScale: 0.80, rimGain: 1.40,
                metalness: 0.85, ambientGain: 1.15)),
            MMDClassRuleEntry(materialClass: .eye, rule: MMDMaterialClassRule(
                specularGain: 1.60, rimGain: 0.6, subsurface: 0.20,
                outlineScale: 0.70, ambientGain: 1.20)),
            MMDClassRuleEntry(materialClass: .emissive, rule: MMDMaterialClassRule(
                rimGain: 1.30, emission: 0.65, ambientGain: 1.25)),
        ])

    // MARK: 星穹铁道

    static let starRail = MMDStyleProfile(
        tagline: "冷调高反差，双色轮廓光",
        features: ["四段锐利色阶", "冷蓝紫暗部", "双色轮廓光", "强金属反射"],
        keyColor: SIMD4<Float>(0.92, 0.95, 1.00, 1),
        keyIntensity: 1.05,
        keyDirection: SIMD3<Float>(0.52, 0.58, -0.58),
        fillColor: SIMD4<Float>(0.46, 0.62, 1.0, 1),
        fillIntensity: 0.45,
        ambientColor: SIMD4<Float>(0.40, 0.46, 0.62, 1),
        ambientIntensity: 0.52,
        skyColor: SIMD4<Float>(0.34, 0.46, 0.78, 1),
        groundColor: SIMD4<Float>(0.14, 0.14, 0.22, 1),
        worldScattering: 0.20,
        worldIntensity: 0.45,
        shadowTint: SIMD4<Float>(0.40, 0.49, 0.68, 0.74),
        rimTint: SIMD4<Float>(0.60, 0.82, 1.00, 0.55),
        secondRimTint: SIMD4<Float>(0.78, 0.62, 1.00, 0.88),
        toonSoftness: 0.14,
        shadowLift: 0.58,
        rimStrength: 0.44,
        specularStrength: 0.62,
        skinScatter: 0.28,
        outlineWidth: 2.4,
        exposure: 1.04,
        contrast: 1.12,
        saturation: 1.06,
        bloom: 0.26,
        vignette: 0.16,
        lightAmbient: 0.52,
        lightFill: 0.45,
        lightRim: 0.44,
        backdropTop: SIMD4<Float>(0.10, 0.13, 0.26, 1),
        backdropBottom: SIMD4<Float>(0.03, 0.04, 0.10, 1),
        backdropGlow: SIMD4<Float>(0.36, 0.48, 1.00, 1),
        tuning: MMDStyleTuning(rimPower: 2.8, specularThreshold: 0.44,
                               specularPowerScale: 1.50, subsurface: 0.28,
                               hairHighlight: 0.46, bloomThreshold: 0.64,
                               toneCurve: 2, highlightTint: 0.18,
                               outlineColorStrength: 0.45, outlineOpacity: 1,
                               backdropGlow: 0.85, backdropVignette: 0.50),
        classRules: [
            MMDClassRuleEntry(materialClass: .skin, rule: MMDMaterialClassRule(
                softnessScale: 1.1, shadowLiftOffset: 0.04,
                shadowTint: SIMD4<Float>(0.56, 0.48, 0.60, 0.66),
                specularGain: 0.60, rimGain: 0.80, subsurface: 1.0, outlineScale: 0.8)),
            MMDClassRuleEntry(materialClass: .hair, rule: MMDMaterialClassRule(
                specularGain: 1.35, rimGain: 1.20, rimPowerScale: 1.15, outlineScale: 1.0)),
            MMDClassRuleEntry(materialClass: .cloth, rule: MMDMaterialClassRule(
                specularGain: 0.80, rimGain: 1.0, outlineScale: 1.0)),
            MMDClassRuleEntry(materialClass: .leather, rule: MMDMaterialClassRule(
                specularGain: 1.30, rimGain: 1.10, outlineScale: 1.1)),
            MMDClassRuleEntry(materialClass: .metal, rule: MMDMaterialClassRule(
                specularGain: 2.00, specularPowerScale: 1.15, rimGain: 1.50,
                metalness: 0.92, ambientGain: 1.2)),
            MMDClassRuleEntry(materialClass: .eye, rule: MMDMaterialClassRule(
                specularGain: 1.80, rimGain: 0.6, outlineScale: 0.72, ambientGain: 1.25)),
            MMDClassRuleEntry(materialClass: .emissive, rule: MMDMaterialClassRule(
                rimGain: 1.40, emission: 0.85, ambientGain: 1.3)),
        ])

    // MARK: 绝区零

    static let zenless = MMDStyleProfile(
        tagline: "硬边漫画色块，街头高饱和",
        features: ["硬边双色阶", "波普式硬高光", "粗黑描边", "橙绿街头轮廓光"],
        keyColor: SIMD4<Float>(1.00, 0.98, 0.94, 1),
        keyIntensity: 1.08,
        keyDirection: SIMD3<Float>(0.35, 0.55, 0.76),
        fillColor: SIMD4<Float>(0.90, 0.80, 0.62, 1),
        fillIntensity: 0.35,
        ambientColor: SIMD4<Float>(0.32, 0.30, 0.36, 1),
        ambientIntensity: 0.50,
        skyColor: SIMD4<Float>(0.50, 0.44, 0.52, 1),
        groundColor: SIMD4<Float>(0.16, 0.12, 0.14, 1),
        worldScattering: 0.12,
        worldIntensity: 0.34,
        shadowTint: SIMD4<Float>(0.30, 0.25, 0.36, 0.84),
        rimTint: SIMD4<Float>(1.00, 0.58, 0.24, 0.15),
        secondRimTint: SIMD4<Float>(0.78, 0.98, 0.36, 0.95),
        toonSoftness: 0.03,
        shadowLift: 0.46,
        rimStrength: 0.32,
        specularStrength: 0.72,
        skinScatter: 0.12,
        outlineWidth: 3.8,
        exposure: 1.04,
        contrast: 1.18,
        saturation: 1.24,
        bloom: 0.10,
        vignette: 0.22,
        lightAmbient: 0.50,
        lightFill: 0.35,
        lightRim: 0.32,
        backdropTop: SIMD4<Float>(0.22, 0.21, 0.25, 1),
        backdropBottom: SIMD4<Float>(0.06, 0.06, 0.08, 1),
        backdropGlow: SIMD4<Float>(1.00, 0.46, 0.18, 1),
        tuning: MMDStyleTuning(rimPower: 1.6, specularThreshold: 0.58,
                               specularPowerScale: 1.90, subsurface: 0.12,
                               hairHighlight: 0.20, bloomThreshold: 0.78,
                               toneCurve: 3, highlightTint: 0.08,
                               outlineColorStrength: 0.20, outlineOpacity: 1,
                               backdropGlow: 0.80, backdropVignette: 0.55),
        classRules: [
            MMDClassRuleEntry(materialClass: .skin, rule: MMDMaterialClassRule(
                softnessScale: 0.9, shadowLiftOffset: 0.06, specularGain: 0.55,
                rimGain: 0.8, subsurface: 1.0, outlineScale: 0.78)),
            MMDClassRuleEntry(materialClass: .hair, rule: MMDMaterialClassRule(
                specularGain: 1.40, rimGain: 1.20, outlineScale: 1.05)),
            MMDClassRuleEntry(materialClass: .cloth, rule: MMDMaterialClassRule(
                specularGain: 0.40, rimGain: 1.15, outlineScale: 1.05)),
            MMDClassRuleEntry(materialClass: .leather, rule: MMDMaterialClassRule(
                specularGain: 1.40, rimGain: 1.15, outlineScale: 1.15)),
            MMDClassRuleEntry(materialClass: .metal, rule: MMDMaterialClassRule(
                specularGain: 2.20, specularPowerScale: 1.20, rimGain: 1.60,
                metalness: 0.95, ambientGain: 1.15)),
            MMDClassRuleEntry(materialClass: .eye, rule: MMDMaterialClassRule(
                specularGain: 2.00, rimGain: 0.5, outlineScale: 0.65, ambientGain: 1.25)),
            MMDClassRuleEntry(materialClass: .emissive, rule: MMDMaterialClassRule(
                rimGain: 1.50, emission: 0.90, ambientGain: 1.3)),
        ])

    // MARK: 写实

    static let realistic = MMDStyleProfile(
        tagline: "物理启发的柔光与电影调色",
        features: ["GGX 镜面高光", "半球环境光", "ACES 电影调色", "细描边"],
        keyColor: SIMD4<Float>(1.00, 0.97, 0.93, 1),
        keyIntensity: 1.15,
        keyDirection: SIMD3<Float>(0.40, 0.80, 0.50),
        fillColor: SIMD4<Float>(0.58, 0.72, 1.0, 1),
        fillIntensity: 0.50,
        ambientColor: SIMD4<Float>(0.45, 0.46, 0.50, 1),
        ambientIntensity: 0.62,
        skyColor: SIMD4<Float>(0.55, 0.68, 0.88, 1),
        groundColor: SIMD4<Float>(0.22, 0.19, 0.17, 1),
        worldScattering: 0.30,
        worldIntensity: 0.50,
        shadowTint: SIMD4<Float>(0.56, 0.58, 0.66, 0.40),
        rimTint: SIMD4<Float>(1.00, 0.95, 0.88, 0.35),
        secondRimTint: SIMD4<Float>(0.60, 0.72, 0.95, 0.30),
        toonSoftness: 0.30,
        shadowLift: 0.55,
        rimStrength: 0.22,
        specularStrength: 0.80,
        skinScatter: 0.22,
        outlineWidth: 1.6,
        exposure: 1.0,
        contrast: 1.06,
        saturation: 1.0,
        bloom: 0.06,
        vignette: 0.10,
        lightAmbient: 0.62,
        lightFill: 0.50,
        lightRim: 0.22,
        backdropTop: SIMD4<Float>(0.34, 0.35, 0.38, 1),
        backdropBottom: SIMD4<Float>(0.08, 0.085, 0.095, 1),
        backdropGlow: SIMD4<Float>(0.85, 0.88, 0.95, 1),
        tuning: MMDStyleTuning(rimPower: 3.2, specularThreshold: 0.35,
                               specularPowerScale: 2.20, subsurface: 0.22,
                               hairHighlight: 0.10, bloomThreshold: 0.80,
                               toneCurve: 2, highlightTint: 0.04,
                               outlineColorStrength: 0.35, outlineOpacity: 0.65,
                               backdropGlow: 0.50, backdropVignette: 0.34),
        classRules: [
            MMDClassRuleEntry(materialClass: .skin, rule: MMDMaterialClassRule(
                softnessScale: 1.2, specularGain: 0.55, rimGain: 0.8, subsurface: 0.7)),
            MMDClassRuleEntry(materialClass: .hair, rule: MMDMaterialClassRule(
                specularGain: 0.90, rimGain: 1.0)),
            MMDClassRuleEntry(materialClass: .cloth, rule: MMDMaterialClassRule(
                specularGain: 0.70, rimGain: 1.0)),
            MMDClassRuleEntry(materialClass: .leather, rule: MMDMaterialClassRule(
                specularGain: 1.10, rimGain: 1.0)),
            MMDClassRuleEntry(materialClass: .metal, rule: MMDMaterialClassRule(
                specularGain: 1.60, specularPowerScale: 1.4, rimGain: 1.2, metalness: 0.7)),
            MMDClassRuleEntry(materialClass: .eye, rule: MMDMaterialClassRule(
                specularGain: 1.20, outlineScale: 0.7, ambientGain: 1.1)),
            MMDClassRuleEntry(materialClass: .emissive, rule: MMDMaterialClassRule(
                emission: 0.55, ambientGain: 1.2)),
        ])
}

// MARK: - 规则求解

enum MMDStyleResolver {

    /// 把画风档案、材质大类与逐材质覆盖合并成一份 GPU 规则。
    static func resolve(style: MMDRenderStyle,
                        renderSettings: MMDRenderSettings,
                        materialClass: MMDMaterialClass,
                        settings: MMDMaterialSettings) -> MMDResolvedMaterialRule {
        let profile = style.profile
        let tuning = renderSettings.tuning
        let classRule = profile.rule(for: materialClass)

        let steps = classRule.rampSteps > 0 ? classRule.rampSteps : style.toonSteps
        let softness = clamp01(renderSettings.toonSoftness * classRule.softnessScale)
        let lift = clamp01(renderSettings.toonShadowLift + classRule.shadowLiftOffset)
        let tint = classRule.shadowTint ?? renderSettings.toonShadowTint
        let tintStrength = clamp01(tint.w)
        let specGain = renderSettings.specularStrength
            * classRule.specularGain * max(0, settings.specularScale)
        let rimGain = renderSettings.toonRim * classRule.rimGain * max(0, settings.rimScale)
        let emission = max(classRule.emission, max(0, settings.emission))
        let metalness = max(classRule.metalness, max(0, settings.metalness))
        // 设置里的透光已包含画风基准；按基准归一后，材质类的
        // subsurface 才是在基准上做倍率。
        var subsurfaceGain: Float = 0
        if classRule.subsurface > 0 {
            let base = max(profile.skinScatter, 0.001)
            subsurfaceGain = clamp01(renderSettings.skinScatter * (classRule.subsurface / base))
        }

        var rule = MMDResolvedMaterialRule()
        rule.ramp = SIMD4<Float>(steps, softness, lift, tintStrength)
        rule.shadow = SIMD4<Float>(tint.x, tint.y, tint.z, specGain)
        rule.specularRim = SIMD4<Float>(tuning.specularPowerScale * classRule.specularPowerScale,
                                        rimGain,
                                        classRule.rimPowerScale,
                                        subsurfaceGain)
        rule.material = SIMD4<Float>(metalness,
                                     classRule.outlineScale,
                                     emission,
                                     Float(materialClass.rawValue))
        return rule
    }

    private static func clamp01(_ value: Float) -> Float {
        max(0, min(1, value))
    }
}
