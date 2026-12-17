//
//  ModelViewerView.swift
//  MMD Studio
//
//  画布：Metal 视图、顶栏/底栏命令、浮动面板与检查器外壳。
//
//  界面按三层组织：顶部浮层（返回、画风条、性能、叠加开关）→ 画布 →
//  底部命令坞与播放条。所有控件来自 StudioDesign，颜色、间距与命中
//  区域统一由设计令牌决定。
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ModelScreen: View {

    let entry: MMDModelEntry
    @EnvironmentObject private var store: MMDStore
    @Environment(\.dismiss) private var dismiss
    @State private var document: MMDModelDocument?
    @State private var loadError: String?

    var body: some View {
        Group {
            if let document {
                ModelViewerView(document: document, title: entry.displayName)
            } else if let loadError {
                StudioEmptyState(symbol: "exclamationmark.triangle",
                                 title: "模型加载失败",
                                 detail: loadError)
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                        .tint(StudioPalette.accent)
                    Text("正在解析 PMX…")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(StudioPalette.inkSecondary)
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        // 导航栏整体隐藏，顶部由画布自己排：返回键、标题、性能胶囊
        // 与画风条都在同一条安全区内，不再和系统导航栏抢位置。
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
        .task {
            guard document == nil, loadError == nil else { return }
            let entry = self.entry
            let store = self.store
            do {
                // 4 万顶点的 PMX 加上挂件，解析要好几秒。放主线程会被
                // 看门狗杀掉，表现为「复杂模型一打开就崩」。
                let loaded = try await Task.detached(priority: .userInitiated) {
                    try store.open(entry)
                }.value
                document = loaded
            } catch {
                loadError = error.localizedDescription
            }
        }
        .onDisappear {
            document?.pause()
            MMDMotionLibrary.shared.purgeSessionCache()
        }
    }
}

/// 加载失败/空状态的标准版式。
struct StudioEmptyState: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(StudioPalette.warning)
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(StudioPalette.ink)
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(StudioPalette.inkSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ModelViewerView: View {

    @ObservedObject var document: MMDModelDocument
    var title: String = ""
    @Environment(\.dismiss) private var dismiss

    @State private var showMaterials = false
    @State private var showTextures = false
    @State private var showMorphs = false
    @State private var showBones = false
    @State private var showSettings = false
    @State private var showLights = false
    @State private var showRenderStudio = false
    @State private var showSceneEditor = false
    @State private var showMotionLibrary = false
    @State private var showExportStudio = false
    @State private var showPoseImporter = false
    @State private var showStyleStudio = false
    @State private var showHUDDetails = false
    @State private var motionError: String?
    @State private var toast: String?
    @State private var isScrubbingInspector = false
    /// 当前打开的浮层面板。用画布内浮层代替系统 Menu：菜单在每秒被性能
    /// 统计刷新的宿主里会不断重建，表现为闪一下、滚动位置弹回顶部。
    @State private var palettePage: CanvasPalette.Page?
    @StateObject private var recorder = MMDScreenRecorder.shared

    private var styleAccent: Color { StudioPalette.accent(for: document.renderSettings.style) }

    var body: some View {
        ZStack {
            MMDMetalView(document: document)
                .ignoresSafeArea()

            VStack(spacing: 8) {
                topBar
                StylePresetBar(selection: $document.renderSettings.style,
                               onTune: { showStyleStudio = true })
                if showHUDDetails {
                    performanceCard
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                HStack {
                    if (inspectorIsOpen || isScrubbingInspector) && document.hasMotion {
                        inspectorScrubBar
                    }
                    Spacer(minLength: 0)
                    displayToggles
                }
                if document.sceneEditEnabled {
                    HStack {
                        CanvasTransformBar(document: document)
                        Spacer(minLength: 0)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)

            if let toast {
                VStack {
                    Spacer()
                    StudioToast(text: toast)
                        .padding(.bottom, 150)
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .allowsHitTesting(false)
            }
            if let page = palettePage {
                paletteOverlay(page)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 6) {
                CanvasCommandBar(
                    hasMotion: document.hasMotion,
                    physicsActive: document.renderSettings.showRigidBodies
                        || document.physicsSettings.mode != .off,
                    activePage: palettePage,
                    showMaterials: showMaterials,
                    showMorphs: showMorphs,
                    showLights: showLights,
                    onMotion: { closePalette(); showMotionLibrary = true },
                    onMaterials: { closePalette(); showMaterials = true },
                    onMorphs: { closePalette(); showMorphs = true },
                    onLights: { closePalette(); showLights = true },
                    onPage: { openPalette($0) }
                )
                compactPlaybackBar
            }
            .padding(.top, 4)
            .background(
                LinearGradient(colors: [Color.black.opacity(0), Color.black.opacity(0.42)],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea(edges: .bottom)
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: .mmdPhotoCaptured)) { note in
            showToast(note.object as? Bool == true ? "渲染图已保存到相册" : "渲染失败，请查看日志")
        }
        .onChange(of: document.renderSettings.style) { _, style in
            document.renderSettings.applyStyleDefaults(style)
        }
        .onReceive(recorder.$lastError.compactMap { $0 }) { error in
            showToast("录制失败：\(error)")
        }
        .onReceive(NotificationCenter.default.publisher(for: .mmdRecordingSaved)) { note in
            showToast(note.object as? Bool == true ? "引擎录制已保存到相册" : "录制保存失败，请查看日志")
        }
        .onReceive(NotificationCenter.default.publisher(for: .mmdMotionLoaded)) { note in
            handleMotionLoaded(note)
        }
        .sheet(isPresented: $showMaterials) {
            InspectorPanel(document: document) {
                MaterialInspectorView(document: document)
            }
        }
        .sheet(isPresented: $showTextures) {
            InspectorPanel(document: document) {
                TextureExportView(document: document)
            }
        }
        .sheet(isPresented: $showMorphs) {
            InspectorPanel(document: document) {
                MorphInspectorView(document: document)
            }
        }
        .sheet(isPresented: $showBones) {
            InspectorPanel(document: document) {
                BoneInspectorView(document: document)
            }
        }
        .sheet(isPresented: $showLights) {
            InspectorPanel(document: document) {
                NavigationStack { LightingInspectorView(document: document) }
            }
        }
        .sheet(isPresented: $showStyleStudio) {
            StyleStudioView(document: document)
        }
        .sheet(isPresented: $showRenderStudio) {
            // 渲染工作台内容多，直接给大窗，自带 NavigationStack。
            RenderStudioView(document: document)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showSceneEditor) {
            InspectorPanel(document: document) {
                NavigationStack { SceneEditorView(document: document) }
            }
        }
        .sheet(isPresented: $showSettings) {
            // SettingsInspectorView 自带 NavigationStack。
            InspectorPanel(document: document) {
                SettingsInspectorView(document: document)
            }
        }
        .sheet(isPresented: $showExportStudio) {
            ExportStudioView(document: document)
        }
        .sheet(isPresented: $showPoseImporter) {
            MMDDocumentPicker(contentTypes: MMDImportTypes.poseImport,
                              allowsMultipleSelection: false,
                              onPick: { urls in
                                  showPoseImporter = false
                                  guard let url = urls.first else { return }
                                  loadPose(url: url)
                              },
                              onCancel: { showPoseImporter = false })
        }
        .sheet(isPresented: $showMotionLibrary) {
            MotionLibraryPicker(document: document)
        }
        .alert("动作加载失败", isPresented: Binding(get: { motionError != nil },
                                                   set: { if !$0 { motionError = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(motionError ?? "")
        }
        .alert("渲染错误", isPresented: Binding(get: { document.errorMessage != nil },
                                               set: { if !$0 { document.errorMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(document.errorMessage ?? "")
        }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack(spacing: 10) {
            StudioIconButton(symbol: "chevron.left", label: "返回模型库", size: 38) {
                dismiss()
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title.isEmpty ? "模型" : title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(StudioPalette.ink)
                    .lineLimit(1)
                Text("\(document.renderSettings.style.rawValue) · \(document.renderSettings.style.shortTag)")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(styleAccent)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            performanceChip
        }
    }

    /// 常驻性能胶囊：只显示帧率与帧耗时，点按展开详细卡片。
    /// 详细卡片放在画风条下方单独一行，永远不会盖住风格按钮。
    private var performanceChip: some View {
        Button {
            withAnimation(.easeOut(duration: 0.18)) { showHUDDetails.toggle() }
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(document.renderStats.fps >= 50 ? StudioPalette.success
                          : (document.renderStats.fps >= 28 ? StudioPalette.warning : StudioPalette.danger))
                    .frame(width: 6, height: 6)
                Text("\(Int(document.renderStats.fps.rounded())) FPS")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(StudioPalette.ink.opacity(0.92))
                if document.renderStats.missingTextures > 0 {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(StudioPalette.warning)
                }
                Image(systemName: showHUDDetails ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(StudioPalette.inkTertiary)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .studioCapsule()
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("实时渲染性能，点按展开详情")
    }

    private var performanceCard: some View {
        StudioCard(padding: 12) {
            HStack {
                StudioSectionHeader(title: "性能监控",
                                    subtitle: "v\(document.appVersionText) · \(document.renderStats.qualityLabel)")
                Spacer(minLength: 0)
                StudioBadge(text: String(format: "%.1f ms", document.renderStats.frameMilliseconds),
                            tint: document.renderStats.frameMilliseconds <= 16.7
                                ? StudioPalette.success : StudioPalette.warning)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8),
                                GridItem(.flexible(), spacing: 8)],
                      alignment: .leading, spacing: 6) {
                metricCell("帧率", String(format: "%.0f FPS", document.renderStats.fps))
                metricCell("CPU / GPU", String(format: "%.1f / %.1f ms",
                                              document.renderStats.cpuMilliseconds,
                                              document.renderStats.gpuMilliseconds))
                metricCell("分辨率", document.renderStats.resolution)
                metricCell("热状态", thermalLabel)
                metricCell("三角面", "\(document.renderStats.triangles)")
                metricCell("绘制调用", "\(document.renderStats.drawCalls)")
                if document.renderStats.missingTextures > 0 {
                    metricCell("缺失贴图", "\(document.renderStats.missingTextures)")
                }
            }
        }
    }

    private func metricCell(_ title: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(StudioPalette.inkTertiary)
            Spacer(minLength: 2)
            Text(value)
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(StudioPalette.ink.opacity(0.9))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    private var thermalLabel: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "正常"
        case .fair: return "偏温"
        case .serious: return "过热"
        case .critical: return "临界"
        @unknown default: return "未知"
        }
    }

    /// 画布右侧的常驻显示开关，横向排成一条胶囊，位于画风条下方。
    private var displayToggles: some View {
        HStack(spacing: 2) {
            overlayToggle("grid", "地面网格", isOn: $document.renderSettings.showGrid)
            overlayToggle("figure.arms.open", "骨架", isOn: $document.renderSettings.showBones)
            overlayToggle("circle.hexagongrid", "刚体", isOn: $document.renderSettings.showRigidBodies)
        }
        .padding(3)
        .studioCapsule()
    }

    private func overlayToggle(_ symbol: String, _ label: String,
                               isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 34, height: 28)
                .foregroundStyle(isOn.wrappedValue ? Color.black.opacity(0.86) : StudioPalette.ink.opacity(0.72))
                .background(isOn.wrappedValue ? StudioPalette.accent : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn.wrappedValue ? .isSelected : AccessibilityTraits())
    }

    private var inspectorIsOpen: Bool {
        showMaterials || showTextures || showMorphs || showBones || showLights ||
        showRenderStudio || showSceneEditor || showSettings || showStyleStudio
    }

    private var inspectorScrubBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "timeline.selection")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(styleAccent)
            Slider(value: Binding(get: { Double(min(document.currentFrame, document.duration)) },
                                  set: { document.seek(to: Float($0)) }),
                   in: 0...Double(max(document.duration, 0.1)),
                   onEditingChanged: { editing in
                       isScrubbingInspector = editing
                       if editing { closeAllInspectors() }
                   })
                .tint(styleAccent)
            Text(document.timeText)
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(StudioPalette.inkSecondary)
                .frame(minWidth: 42, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .studioCapsule()
    }

    private func closeAllInspectors() {
        showMaterials = false
        showTextures = false
        showMorphs = false
        showBones = false
        showLights = false
        showRenderStudio = false
        showSceneEditor = false
        showSettings = false
    }

    // MARK: - 画布浮层（物理 / 更多 / 播放）

    @ViewBuilder
    private func paletteOverlay(_ page: CanvasPalette.Page) -> some View {
        Color.black.opacity(0.16)
            .ignoresSafeArea()
            .onTapGesture { closePalette() }
            .transition(.opacity)

        VStack(spacing: 0) {
            Spacer(minLength: 0)
            CanvasPalette(page: page,
                          document: document,
                          isRecording: recorder.isRecording,
                          accent: styleAccent,
                          onAction: handlePaletteAction,
                          onClose: closePalette)
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func openPalette(_ page: CanvasPalette.Page) {
        if palettePage == page { closePalette(); return }
        if !inspectorIsOpen { document.canvasLift = 0.30 }
        withAnimation(.easeOut(duration: 0.2)) { palettePage = page }
    }

    private func closePalette() {
        guard palettePage != nil else { return }
        withAnimation(.easeIn(duration: 0.16)) { palettePage = nil }
        if !inspectorIsOpen { document.canvasLift = 0 }
    }

    private func handlePaletteAction(_ action: CanvasPalette.Action) {
        closePalette()
        switch action {
        case .motionLibrary: showMotionLibrary = true
        case .bones: showBones = true
        case .textures: showTextures = true
        case .scene: showSceneEditor = true
        case .renderStudio: showRenderStudio = true
        case .exportStudio: showExportStudio = true
        case .pose: showPoseImporter = true
        case .settings: showSettings = true
        case .styleStudio: showStyleStudio = true
        case .photo:
            NotificationCenter.default.post(name: .mmdCapturePhoto,
                                            object: NSNumber(value: document.renderSettings.photoScale))
        case .record:
            if recorder.isRecording {
                recorder.stop()
                showToast("正在保存引擎录制…")
            } else {
                recorder.start()
                showToast("开始引擎录制（不含界面控件）")
            }
        case .resetCamera:
            NotificationCenter.default.post(name: .mmdResetCamera, object: nil)
            showToast("视角已重置")
        case .resetPhysics:
            document.resetPhysics()
            showToast("物理已重置")
        case .removeMotion:
            document.removeMotion()
            showToast("已移除动作")
        }
    }

    private var compactPlaybackBar: some View {
        HStack(spacing: 8) {
            if document.hasMotion {
                Button {
                    document.togglePlayback()
                } label: {
                    Image(systemName: document.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Color.black.opacity(0.86))
                        .frame(width: 34, height: 34)
                        .background(styleAccent, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(document.isPlaying ? "暂停" : "播放")

                Text(document.timeText)
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(StudioPalette.ink.opacity(0.82))
                    .frame(minWidth: 44, alignment: .leading)

                Slider(value: Binding(get: { Double(min(document.currentFrame, document.duration)) },
                                      set: { document.seek(to: Float($0)) }),
                       in: 0...Double(max(document.duration, 0.1)))
                    .tint(styleAccent)
                    .frame(minWidth: 80)

                Text(document.durationText)
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(StudioPalette.inkTertiary)
                    .frame(minWidth: 36, alignment: .trailing)

                Button {
                    openPalette(.playback)
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .foregroundStyle(palettePage == .playback ? styleAccent : StudioPalette.ink.opacity(0.85))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("播放设置")
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "figure.walk")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(StudioPalette.inkTertiary)
                    Text("未加载动作 · 点下方「动作」选择")
                        .font(.system(size: 10))
                        .foregroundStyle(StudioPalette.inkTertiary)
                    Spacer(minLength: 2)
                    Text("30 FPS")
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(StudioPalette.inkTertiary.opacity(0.7))
                }
                .padding(.horizontal, 2)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .studioCapsule()
        .padding(.horizontal, 12)
        .padding(.bottom, 2)
    }

    private func showToast(_ text: String) {
        withAnimation(.easeOut(duration: 0.2)) { toast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            withAnimation(.easeIn(duration: 0.25)) { toast = nil }
        }
    }

    private func loadPose(url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let count = try document.loadPose(url: url)
            showToast("VPD 姿势已套用：\(count) 骨骼")
        } catch {
            motionError = error.localizedDescription
        }
    }

    private func handleMotionLoaded(_ note: Notification) {
        if let text = note.object as? String { showToast(text) }
    }
}

extension Notification.Name {
    static let mmdResetCamera = Notification.Name("mmdResetCameraNotification")
    static let mmdCapturePhoto = Notification.Name("mmdCapturePhotoNotification")
    static let mmdPhotoCaptured = Notification.Name("mmdPhotoCapturedNotification")
    static let mmdMotionLoaded = Notification.Name("mmdMotionLoadedNotification")
}

/// 选中场景物体的类 Blender 变换控件。
private struct CanvasTransformBar: View {
    @ObservedObject var document: MMDModelDocument

    private var targetName: String {
        if let id = document.selectedAttachmentID,
           let item = document.attachments.first(where: { $0.id == id }) { return item.name }
        if let id = document.selectedLightID,
           let light = document.renderSettings.lights.first(where: { $0.id == id }) { return light.name }
        if document.model.bones.indices.contains(document.selectedBoneIndex) {
            return document.model.bones[document.selectedBoneIndex].name
        }
        return "未选择物件"
    }

    var body: some View {
        HStack(spacing: 4) {
            Text(targetName)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
                .frame(maxWidth: 82, alignment: .leading)
            ForEach(MMDTransformMode.allCases) { mode in
                Button {
                    document.transformMode = mode
                } label: {
                    Image(systemName: mode.symbolName)
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 28, height: 28)
                        .foregroundStyle(document.transformMode == mode
                                         ? Color.black.opacity(0.86)
                                         : StudioPalette.ink.opacity(0.8))
                        .background(document.transformMode == mode
                                    ? StudioPalette.accent
                                    : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(mode.rawValue)
            }
            Rectangle().fill(StudioPalette.stroke).frame(width: 1, height: 18)
            ForEach(MMDTransformAxis.allCases) { axis in
                Button(axis.rawValue) { document.transformAxis = axis }
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(document.transformAxis == axis ? StudioPalette.accent : StudioPalette.ink.opacity(0.72))
                    .frame(minWidth: 24, minHeight: 28)
                    .buttonStyle(.plain)
            }
            Button { document.sceneEditEnabled = false } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 26, height: 26)
                    .foregroundStyle(StudioPalette.ink.opacity(0.75))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("退出变换模式")
        }
        .foregroundStyle(StudioPalette.ink.opacity(0.9))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .studioCapsule()
    }
}

/// 常驻画风条：五个预设（含写实）一次点击切换，右端是风格工作台入口。
private struct StylePresetBar: View {
    @Binding var selection: MMDRenderStyle
    let onTune: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(MMDRenderStyle.allCases) { style in
                        StudioChip(title: style.rawValue,
                                   symbol: styleSymbol(style),
                                   isActive: style == selection,
                                   tint: StudioPalette.accent(for: style)) {
                            withAnimation(.easeOut(duration: 0.18)) {
                                selection = style
                            }
                        }
                    }
                }
                .padding(.vertical, 1)
            }
            Rectangle()
                .fill(StudioPalette.stroke)
                .frame(width: 1, height: 20)
            StudioIconButton(symbol: "slider.horizontal.3",
                             label: "打开风格工作台",
                             tint: StudioPalette.accent(for: selection),
                             size: 32,
                             action: onTune)
        }
        .padding(.leading, 5)
        .padding(.trailing, 4)
        .padding(.vertical, 3)
        .studioGlass(radius: 19)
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
}

/// 底部主命令坞：固定六格 —— 动作、材质、表情、灯光、物理、更多。
private struct CanvasCommandBar: View {

    let hasMotion: Bool
    let physicsActive: Bool
    let activePage: CanvasPalette.Page?
    let showMaterials: Bool
    let showMorphs: Bool
    let showLights: Bool
    let onMotion: () -> Void
    let onMaterials: () -> Void
    let onMorphs: () -> Void
    let onLights: () -> Void
    let onPage: (CanvasPalette.Page) -> Void

    private var accent: Color { StudioPalette.accent }

    var body: some View {
        HStack(spacing: 2) {
            cell("figure.walk", "动作", active: hasMotion, action: onMotion)
            cell("paintpalette.fill", "材质", active: showMaterials, action: onMaterials)
            cell("face.smiling", "表情", active: showMorphs, action: onMorphs)
            cell("lightbulb.fill", "灯光", active: showLights, action: onLights)
            cell("circle.hexagongrid.fill", "物理",
                 active: physicsActive || activePage == .physics,
                 action: { onPage(.physics) })
            cell("ellipsis.circle.fill", "更多",
                 active: activePage == .more,
                 action: { onPage(.more) })
        }
        .padding(4)
        .studioGlass(radius: 18, shadow: true)
        .padding(.horizontal, 10)
    }

    private func cell(_ symbol: String, _ label: String, active: Bool,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .frame(height: 22)
                Text(label)
                    .font(.system(size: 9.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(active ? accent : StudioPalette.ink.opacity(0.78))
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(active ? accent.opacity(0.16) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : AccessibilityTraits())
    }
}

/// 画布浮层面板：物理 / 更多 / 播放。全部由 StudioDesign 控件拼装。
private struct CanvasPalette: View {

    enum Page: String, Identifiable {
        case physics, more, playback

        var id: String { rawValue }

        var title: String {
            switch self {
            case .physics: return "物理"
            case .more: return "更多"
            case .playback: return "播放"
            }
        }

        var symbol: String {
            switch self {
            case .physics: return "circle.hexagongrid.fill"
            case .more: return "ellipsis.circle.fill"
            case .playback: return "play.circle.fill"
            }
        }

        /// 面板高度取内容量级：物理三项、播放四组、更多十几行（超出就滚动）。
        var height: CGFloat {
            switch self {
            case .physics: return 336
            case .playback: return 372
            case .more: return 430
            }
        }
    }

    /// 面板里除开关以外、需要由画布执行的动作。
    enum Action {
        case motionLibrary, bones, textures, scene, renderStudio, exportStudio
        case styleStudio, photo, record, pose, settings
        case resetCamera, resetPhysics, removeMotion
    }

    let page: Page
    @ObservedObject var document: MMDModelDocument
    let isRecording: Bool
    let accent: Color
    let onAction: (Action) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            StudioPanelHeader(title: page.title, subtitle: nil, onClose: onClose)
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.5)
            ScrollView {
                VStack(spacing: 0) { content }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(height: page.height)
        .studioGlass(radius: 22, shadow: true)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var content: some View {
        switch page {
        case .physics: physicsContent
        case .more: moreContent
        case .playback: playbackContent
        }
    }

    // MARK: 物理

    @ViewBuilder
    private var physicsContent: some View {
        sectionHeader("解算模式")
        VStack(alignment: .leading, spacing: 8) {
            StudioSegmented(options: MMDPhysicsMode.allCases.map { (value: $0, title: $0.title) },
                            selection: $document.physicsSettings.mode,
                            tint: accent)
            Text(document.physicsSettings.mode.detail)
                .font(.system(size: 10))
                .foregroundStyle(StudioPalette.inkTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 8)
        .padding(.bottom, 6)

        sectionHeader("显示")
        StudioToggleRow(symbol: "circle.hexagongrid", title: "显示刚体",
                        isOn: $document.renderSettings.showRigidBodies, tint: accent)
        StudioDivider()
        StudioToggleRow(symbol: "circle.dotted", title: "显示碰撞球",
                        isOn: $document.renderSettings.showPhysicsColliders, tint: accent)

        sectionHeader("操作")
        StudioRow(symbol: "arrow.triangle.2.circlepath", title: "重置物理",
                  detail: "把刚体与弹簧链放回初始状态", tint: accent) {
            onAction(.resetPhysics)
        }
    }

    // MARK: 更多

    @ViewBuilder
    private var moreContent: some View {
        VStack(spacing: 0) {
            sectionHeader("工作台")
            StudioRow(symbol: "slider.horizontal.3", title: "风格工作台",
                      detail: "光效、材质体系、后期与描边", tint: accent) { onAction(.styleStudio) }
            StudioDivider()
            StudioRow(symbol: "wand.and.stars", title: "渲染工作台",
                      detail: "完整渲染参数", tint: accent) { onAction(.renderStudio) }
            StudioDivider()
            StudioRow(symbol: "cube.transparent", title: "场景与背景", tint: accent) { onAction(.scene) }
            StudioDivider()
            StudioRow(symbol: "photo.on.rectangle.angled", title: "贴图清单", tint: accent) { onAction(.textures) }
            StudioDivider()
            StudioRow(symbol: "figure.stand", title: "骨骼列表", tint: accent) { onAction(.bones) }
        }
        VStack(spacing: 0) {
            sectionHeader("画布")
            StudioRow(symbol: "arrow.counterclockwise", title: "重置视角", tint: accent) { onAction(.resetCamera) }
            StudioDivider()
            StudioToggleRow(symbol: "grid", title: "地面网格",
                            isOn: $document.renderSettings.showGrid, tint: accent)
            StudioDivider()
            StudioToggleRow(symbol: "circle.dashed", title: "地面阴影",
                            isOn: $document.renderSettings.showGroundShadow, tint: accent)
            StudioDivider()
            StudioToggleRow(symbol: "speedometer", title: "性能监控",
                            isOn: $document.renderSettings.showPerformanceHUD, tint: accent)
        }
        VStack(spacing: 0) {
            sectionHeader("输出")
            StudioRow(symbol: "camera.fill", title: "保存渲染图", tint: accent) { onAction(.photo) }
            StudioDivider()
            StudioRow(symbol: isRecording ? "stop.circle.fill" : "record.circle",
                      title: isRecording ? "停止录制" : "录制视频",
                      tint: isRecording ? StudioPalette.danger : accent) { onAction(.record) }
            StudioDivider()
            StudioRow(symbol: "square.and.arrow.up", title: "导出工作室", tint: accent) { onAction(.exportStudio) }
        }
        VStack(spacing: 0) {
            sectionHeader("其它")
            StudioRow(symbol: "figure.stand", title: "导入 VPD 姿势", tint: accent) { onAction(.pose) }
            StudioDivider()
            StudioRow(symbol: "gearshape.fill", title: "全部设置", tint: accent) { onAction(.settings) }
        }
    }

    // MARK: 播放

    @ViewBuilder
    private var playbackContent: some View {
        VStack(spacing: 0) {
            sectionHeader("播放")
            StudioToggleRow(symbol: "repeat", title: "循环播放",
                            isOn: $document.loopPlayback, tint: accent)
            StudioDivider()
            VStack(alignment: .leading, spacing: 8) {
                Text("播放速度")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(StudioPalette.ink.opacity(0.88))
                StudioSegmented(options: [(value: Float(0.5), title: "0.5x"),
                                          (value: Float(1.0), title: "1.0x"),
                                          (value: Float(1.5), title: "1.5x"),
                                          (value: Float(2.0), title: "2.0x")],
                                selection: Binding<Float>(get: { document.playbackSpeed },
                                                          set: { document.playbackSpeed = $0 }),
                                tint: accent)
            }
            .padding(.vertical, 8)
            if document.hasCameraMotion {
                sectionHeader("相机")
                StudioToggleRow(symbol: "video.fill", title: "使用 VMD 相机",
                                isOn: $document.useCameraMotion, tint: accent)
            }
        }
        VStack(spacing: 0) {
            sectionHeader("动作")
            StudioRow(symbol: "arrow.triangle.2.circlepath", title: "动作库 / 更换动作",
                      tint: accent) { onAction(.motionLibrary) }
            StudioDivider()
            StudioRow(symbol: "figure.stand", title: "导入 VPD 姿势", tint: accent) { onAction(.pose) }
            StudioDivider()
            StudioRow(symbol: "trash", title: "移除动作", tint: StudioPalette.danger,
                      destructive: true) { onAction(.removeMotion) }
        }
    }

    // MARK: 行工具

    private func sectionHeader(_ title: String) -> some View {
        StudioSectionHeader(title: title)
            .padding(.top, 12)
            .padding(.bottom, 4)
    }
}

/// 所有画布检查器（材质 / 表情 / 灯光 / 设置…）共用的外壳。
///
/// 1. 统一半高、圆角、毛玻璃；
/// 2. 面板出现时抬高 `canvasLift`，渲染器把画面上移并轻微缩小；
/// 3. 只有顶部横条能改高度，内容区拖动只滚列表。
private struct InspectorPanel<Content: View>: View {

    @ObservedObject var document: MMDModelDocument
    @ViewBuilder var content: () -> Content

    @State private var detent: PresentationDetent = .fraction(0.46)

    var body: some View {
        content()
            .preferredColorScheme(.dark)
            .presentationDetents([.fraction(0.46), .large], selection: $detent)
            .presentationContentInteraction(.scrolls)
            .presentationBackground(.ultraThinMaterial)
            .presentationCornerRadius(24)
            .presentationDragIndicator(.visible)
            .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.46)))
            .onAppear { document.canvasLift = 0.34 }
            .onDisappear { document.canvasLift = 0 }
    }
}

// MARK: - 贴图导出

private struct TextureExportView: View {
    @ObservedObject var document: MMDModelDocument
    @Environment(\.dismiss) private var dismiss

    @State private var items: [MMDTextureExportItem] = []
    @State private var summary: MMDTextureExportSummary?
    @State private var errorText: String?
    @State private var exporting = false
    @State private var sharePayload: SharePayload?

    var body: some View {
        NavigationStack {
            List {
                Section("贴图清单") {
                    LabeledContent("模型贴图条目", value: "\(items.count)")
                    LabeledContent("已找到", value: "\(items.filter { !$0.isMissing }.count)")
                    if missingCount > 0 {
                        LabeledContent("缺失", value: "\(missingCount)")
                            .foregroundStyle(.orange)
                    }
                    Text("导出会按原始文件复制，保留 PNG/JPG/BMP/TGA/DDS 原格式，不转码、不压缩。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Section("文件") {
                    if items.isEmpty {
                        Text("当前模型没有贴图条目。")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(items) { item in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: item.isMissing ? "exclamationmark.triangle.fill" : "photo")
                                    .foregroundStyle(item.isMissing ? Color.orange : Color.cyan)
                                    .frame(width: 18)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.fileName)
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                    Text(item.path)
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                    if let bytes = item.byteCount {
                                        Text(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
                                            .font(.system(size: 9, design: .monospaced))
                                            .foregroundStyle(.white.opacity(0.35))
                                    }
                                }
                                Spacer(minLength: 2)
                                Text(item.isMissing ? "缺失" : "原图")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(item.isMissing ? Color.orange : Color.green)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                if let summary {
                    Section("导出完成") {
                        LabeledContent("已导出", value: "\(summary.exported) 个文件")
                        if summary.missing > 0 {
                            LabeledContent("缺失/失败", value: "\(summary.missing)")
                                .foregroundStyle(.orange)
                        }
                        Text(summary.directory.path)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        Button {
                            UIPasteboard.general.string = summary.directory.path
                        } label: {
                            Label("复制导出目录", systemImage: "doc.on.doc")
                        }
                        Button {
                            sharePayload = SharePayload(items: [summary.manifestURL])
                        } label: {
                            Label("分享清单", systemImage: "square.and.arrow.up")
                        }
                        Text("也可以打开系统「文件」App → 浏览 → 我的 iPhone → MMD Studio → Exports → Textures 直接取用。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                if let errorText {
                    Section {
                        Text(errorText)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("贴图导出")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        exportAll()
                    } label: {
                        if exporting { ProgressView().scaleEffect(0.8) }
                        else { Label("导出", systemImage: "square.and.arrow.down") }
                    }
                    .disabled(exporting || items.isEmpty)
                }
            }
            .onAppear { reload() }
            .sheet(item: $sharePayload) { payload in
                ActivityView(items: payload.items)
            }
        }
    }

    private var missingCount: Int { items.filter { $0.isMissing }.count }

    private func reload() {
        items = MMDTextureExporter.items(model: document.model,
                                         baseDirectory: document.baseDirectory,
                                         fallbackRoot: document.fallbackRoot)
        errorText = nil
    }

    private func exportAll() {
        guard !exporting else { return }
        exporting = true
        errorText = nil
        let model = document.model
        let baseDirectory = document.baseDirectory
        let fallbackRoot = document.fallbackRoot
        let items = self.items
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let result = try MMDTextureExporter.export(model: model,
                                                           baseDirectory: baseDirectory,
                                                           fallbackRoot: fallbackRoot,
                                                           items: items)
                DispatchQueue.main.async {
                    summary = result
                    exporting = false
                }
            } catch {
                DispatchQueue.main.async {
                    errorText = error.localizedDescription
                    exporting = false
                    MMDLog.shared.error("Texture export request failed: \(error.localizedDescription)",
                                        category: "Texture")
                }
            }
        }
    }
}
