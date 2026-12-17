//
//  MMDRenderer.swift
//  MMD Studio
//
//  Metal 渲染器：主画面、离屏出图、骨骼与物理调试线框。
//

import Foundation
import Metal
import MetalKit
import QuartzCore
import UIKit
import simd

struct MMDDrawVertex {
    var position: SIMD3<Float>
    var color: SIMD4<Float>
}

private final class MMDAttachmentRenderItem {
    let id: UUID
    let model: PMXModel
    let mesh: MMDMesh
    let skeleton: MMDSkeleton
    let materialSettings: [MMDMaterialSettings]
    let baseDirectory: URL
    let fallbackRoot: URL?
    var paletteBuffer: MTLBuffer?
    var paletteCapacity = 0
    let physics = MMDSpringPhysics()

    init(attachment: MMDAttachment, mesh: MMDMesh) {
        id = attachment.id
        model = attachment.model
        self.mesh = mesh
        skeleton = MMDSkeleton(model: attachment.model)
        materialSettings = attachment.model.materials.enumerated().map {
            MMDMaterialSettings(material: $0.element, index: $0.offset)
        }
        baseDirectory = attachment.baseDirectory
        fallbackRoot = attachment.fallbackRoot
        physics.prepare(model: attachment.model)
    }
}

final class MMDRenderer: NSObject, MTKViewDelegate {

    static weak var active: MMDRenderer?

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private weak var view: MTKView?
    weak var document: MMDModelDocument?

    private var meshOpaquePipeline: MTLRenderPipelineState!
    private var meshTransparentPipeline: MTLRenderPipelineState!
    private var edgePipeline: MTLRenderPipelineState!
    private var contactShadowPipeline: MTLRenderPipelineState!
    private var backdropPipeline: MTLRenderPipelineState!
    private var backdropImagePipeline: MTLRenderPipelineState!
    private var backdropTextureCache: [String: MTLTexture] = [:]
    private var gridPipeline: MTLRenderPipelineState!
    private var overlayPipeline: MTLRenderPipelineState!

    private var opaqueDepthState: MTLDepthStencilState!
    private var liningDepthState: MTLDepthStencilState!
    private var overlayDepthState: MTLDepthStencilState!
    private var gizmoDepthState: MTLDepthStencilState!
    private var shadowDepthState: MTLDepthStencilState!

    private var mesh: MMDMesh?
    private var skeleton: MMDSkeleton?
    private var textures: MMDTextureLibrary?
    private var baseDirectory: URL?
    private var fallbackRoot: URL?
    private var loadedRevision = -1
    private var loadedDocumentID: ObjectIdentifier?
    private var loadedUVFlip = false
    private var loadedSceneRevision = -1
    private var attachmentItems: [UUID: MMDAttachmentRenderItem] = [:]
    private var currentPose: MMDSkeletonPose?
    /// 屏幕渲染专用的「让位」中间值。面板开合时 document.canvasLift 是跳变，
    /// 这里每帧向目标逼近，画面就不会瞬移。
    private var smoothedCanvasLift: Float = 0
    private var lastMorphWeights: [Float] = []
    /// 静止位置与工作用的 Morph 缓冲。`MMDMorphController.positions`
    /// 以前每次变化都分配两个完整顶点数组；4 万顶点的模型上，
    /// 表情滑杆一动就是一兆字节的反复分配。
    private var basePositions: [SIMD3<Float>] = []
    private var morphedPositions: [SIMD3<Float>] = []
    private var resolvedWeightsScratch: [Float] = []
    private var groupAdditionsScratch: [Float] = []

    var camera = MMDOrbitCamera()
    var onRenderScaleChange: ((CGFloat) -> Void)?
    private var autoOrbitEnabled = false
    private var lastAutoOrbitTime: CFTimeInterval = 0

    private var photoCompletion: ((UIImage?) -> Void)?
    private var photoPending = false
    private var photoRestoreScale: CGFloat?
    private var engineCaptureHandler: ((Data, Int, Int, Int) -> Void)?
    private var lastEngineCaptureTime: CFTimeInterval = 0
    private let engineCaptureInterval: CFTimeInterval = 1.0 / 30.0

    private var renderScale: CGFloat = 1.0

    /// 复用的离屏渲染目标。以前每帧分配三张纹理
    /// （MSAA 颜色、解析、深度），4K 下就是几十 MB，
    /// 也是导出跑不到目标帧率的主因。
    private struct CaptureTargets {
        let width: Int
        let height: Int
        let sampleCount: Int
        let resolve: MTLTexture
        let msaa: MTLTexture?
        let depth: MTLTexture
    }
    private var cachedCaptureTargets: CaptureTargets?
    /// 零拷贝导出路径复用的纯深度附件。
    private var cachedCaptureDepth: (width: Int, height: Int, texture: MTLTexture)?
    /// 复用的回读缓冲。导出的每一帧都新分配一个 4K RGBA 数组，
    /// 等于 33 MB 的反复分配，也是长导出期间
    /// 内存压力的主要来源。
    private var captureBytesScratch = [UInt8]()
    private var appliedQuality: MMDQualityMode?
    private var lastQualityCheck = CACurrentMediaTime()
    private var lastAdaptiveChange = CACurrentMediaTime()

    private let statsLock = NSLock()
    private var statsWindowStart = CACurrentMediaTime()
    private var statsFrames = 0
    private var statsCPUSum: Double = 0
    private var statsGPUSum: Double = 0
    private var statsDrawSum = 0
    private var statsTriangleSum = 0
    private var lastDrawCalls = 0
    private var lastTriangles = 0

    private var gridBuffer: MTLBuffer?
    private var gridVertexCount = 0
    private var groundShadowBuffer: MTLBuffer?
    private var groundShadowVertexCount = 0

    private var overlayBuffer: MTLBuffer?
    private var overlayCapacity = 0
    private var overlayAllocated = 0

    private var paletteBuffer: MTLBuffer?
    private var paletteCapacity = 0

    init?(view: MTKView) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.commandQueue = queue
        self.view = view

        super.init()

        view.device = device
        // 引擎录制要把解析后的 drawable 拷进共享缓冲。
        // 默认的 framebuffer-only drawable 会让这次拷贝非法。
        view.framebufferOnly = false
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.depthStencilPixelFormat = .depth32Float
        view.sampleCount = 4
        view.preferredFramesPerSecond = max(60, UIScreen.main.maximumFramesPerSecond)
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.clearColor = MTLClearColor(red: 0.1, green: 0.11, blue: 0.14, alpha: 1)
        view.delegate = self

        do {
            try buildPipelines(sampleCount: view.sampleCount)
        } catch {
            assertionFailure("Metal pipeline creation failed: \(error)")
            return nil
        }
        textures = MMDTextureLibrary(device: device, commandQueue: queue)
    }

    // MARK: - 管线搭建

    private func buildPipelines(sampleCount: Int) throws {
        guard let library = device.makeDefaultLibrary() else {
            throw MMDLoadError.io("找不到默认 Metal 着色器库，请确认 Shaders.metal 已加入目标")
        }

        func makePipeline(_ vertex: String, _ fragment: String,
                          blending: Bool,
                          sampleCount: Int) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: vertex)
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm_srgb
            descriptor.depthAttachmentPixelFormat = .depth32Float
            descriptor.rasterSampleCount = sampleCount
            if blending {
                let attachment = descriptor.colorAttachments[0]!
                attachment.isBlendingEnabled = true
                attachment.rgbBlendOperation = .add
                attachment.alphaBlendOperation = .add
                attachment.sourceRGBBlendFactor = .sourceAlpha
                attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
                attachment.sourceAlphaBlendFactor = .one
                attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }

        meshOpaquePipeline = try makePipeline("mmd_mesh_vertex", "mmd_mesh_fragment", blending: false, sampleCount: sampleCount)
        meshTransparentPipeline = try makePipeline("mmd_mesh_vertex", "mmd_mesh_fragment", blending: true, sampleCount: sampleCount)
        edgePipeline = try makePipeline("mmd_edge_vertex", "mmd_edge_fragment", blending: true, sampleCount: sampleCount)
        contactShadowPipeline = try makePipeline("mmd_contact_shadow_vertex", "mmd_contact_shadow_fragment", blending: true, sampleCount: sampleCount)
        backdropPipeline = try makePipeline("mmd_backdrop_vertex", "mmd_backdrop_fragment", blending: false, sampleCount: sampleCount)
        backdropImagePipeline = try makePipeline("mmd_backdrop_vertex", "mmd_backdrop_image_fragment", blending: false, sampleCount: sampleCount)
        gridPipeline = try makePipeline("mmd_grid_vertex", "mmd_grid_fragment", blending: true, sampleCount: sampleCount)
        overlayPipeline = try makePipeline("mmd_overlay_vertex", "mmd_overlay_fragment", blending: true, sampleCount: sampleCount)

        let opaque = MTLDepthStencilDescriptor()
        opaque.depthCompareFunction = .lessEqual
        opaque.isDepthWriteEnabled = true
        opaqueDepthState = device.makeDepthStencilState(descriptor: opaque)

        // 内衬用严格小于。
        //
        // 内衬（裙内 / 带内）常常是外层的一片复制：顶点、UV、深度几乎一模一样，
        // 有的还比外层多出几毫米。用 lessEqual 时「深度相等也算通过」，内衬
        // 后画就必然盖掉外层 —— 一开「裙内」，整片下摆被素色衬布糊住，外裙的
        // 印花消失，就是这个现象。严格小于等于「先到的赢」，配合绘制时给内衬
        // 加的一点深度偏移，和外层重合的内衬一律判负；它真正露出来的地方
        // （裙摆翻开、从下往上看）没有外层挡着，照常绘制。
        let lining = MTLDepthStencilDescriptor()
        lining.depthCompareFunction = .less
        lining.isDepthWriteEnabled = true
        liningDepthState = device.makeDepthStencilState(descriptor: lining)

        let overlay = MTLDepthStencilDescriptor()
        overlay.depthCompareFunction = .lessEqual
        overlay.isDepthWriteEnabled = false
        overlayDepthState = device.makeDepthStencilState(descriptor: overlay)

        let gizmo = MTLDepthStencilDescriptor()
        gizmo.depthCompareFunction = .always
        gizmo.isDepthWriteEnabled = false
        gizmoDepthState = device.makeDepthStencilState(descriptor: gizmo)

        let shadow = MTLDepthStencilDescriptor()
        shadow.depthCompareFunction = .lessEqual
        shadow.isDepthWriteEnabled = false
        shadowDepthState = device.makeDepthStencilState(descriptor: shadow)
    }

    // MARK: - 文档加载

    private func reloadIfNeeded() {
        guard let document else { return }
        let model = document.model
        let identifier = ObjectIdentifier(document)
        let flipV = document.renderSettings.uvFlipV
        if loadedRevision == document.modelRevision && loadedDocumentID == identifier
            && loadedUVFlip == flipV && loadedSceneRevision == document.sceneRevision {
            return
        }

        let isDocumentChange = loadedDocumentID != identifier
        if isDocumentChange { attachmentItems.removeAll() }
        do {
            let mesh = try MMDMeshBuilder(device: device).build(model: model, flipV: flipV)
            self.mesh = mesh
            self.skeleton = MMDSkeleton(model: model)
            basePositions = model.vertices.map { $0.position }
            morphedPositions = basePositions
            // 这两个缓冲只在 refreshMorphPositions 里成对重建。
            // 这里若只给其中一个预分配尺寸，
            // `groupAdditionsScratch` 会停在上一个模型的长度，
            // 组 Morph 传播随后就越界索引 ——
            // draw() 里直接触发 Swift 硬崩。凡是带动画的模型都会挂，
            // 而简单的道具（没有 Morph）反而正常。
            resolvedWeightsScratch = []
            groupAdditionsScratch = []
            baseDirectory = document.baseDirectory
            fallbackRoot = document.fallbackRoot
            loadedRevision = document.modelRevision
            loadedDocumentID = identifier
            loadedUVFlip = flipV
            lastMorphWeights = []
            if isDocumentChange {
                camera.fit(bounds: mesh.bounds)
                rebuildGroundOverlays(bounds: mesh.bounds)
            }
            refreshMorphPositions(document: document, model: model,
                                  frame: document.renderFrame, force: true)
            reloadAttachments(document: document)
            loadedSceneRevision = document.sceneRevision
            textureCacheWillChange()
        } catch {
            mesh = nil
            document.errorMessage = error.localizedDescription
            loadedRevision = document.modelRevision
            loadedDocumentID = identifier
        }
    }

    private func reloadAttachments(document: MMDModelDocument) {
        let activeIDs = Set(document.attachments.map(\.id))
        attachmentItems = attachmentItems.filter { activeIDs.contains($0.key) }
        for attachment in document.attachments where attachmentItems[attachment.id] == nil {
            do {
                let mesh = try MMDMeshBuilder(device: device).build(model: attachment.model,
                                                                    flipV: document.renderSettings.uvFlipV)
                attachmentItems[attachment.id] = MMDAttachmentRenderItem(attachment: attachment, mesh: mesh)
                MMDLog.shared.info("Attachment mesh ready: \(attachment.name), triangles=\(mesh.subMeshes.reduce(0) { $0 + $1.indexCount / 3 })", category: "Scene")
            } catch {
                MMDLog.shared.error("Attachment mesh failed: \(attachment.name): \(error.localizedDescription)", category: "Scene")
            }
        }
    }

    private func textureCacheWillChange() {
        // 纹理库有意跨帧保留，但换了网格或基础目录，
        // 所有解析过的路径都失效。
        textures?.clearCache()
    }

    private func drawBackdrop(encoder: MTLRenderCommandEncoder,
                              settings: MMDRenderSettings,
                              aspect: Float,
                              document: MMDModelDocument) {
        if let path = settings.backgroundImagePath, !path.isEmpty,
           let texture = backdropTexture(path: path) {
            encoder.setRenderPipelineState(backdropImagePipeline)
            encoder.setDepthStencilState(overlayDepthState)
            var params = SIMD4<Float>(Float(texture.width) / Float(max(1, texture.height)),
                                      aspect, 0, 0)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.setFragmentBytes(&params, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            return
        }
        encoder.setRenderPipelineState(backdropPipeline)
        encoder.setDepthStencilState(overlayDepthState)
        var backdrop = makeBackdrop(document: document)
        encoder.setFragmentBytes(&backdrop, length: MemoryLayout<MMDStudioBackdropUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private func backdropTexture(path: String) -> MTLTexture? {
        if let cached = backdropTextureCache[path] { return cached }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path),
              let texture = textures?.loadFileTexture(url: url) else { return nil }
        backdropTextureCache[path] = texture
        return texture
    }

    // MARK: - 截图

    /// 为离线视频导出驱动一帧确定性渲染。
    /// 文档在主线程推进，因为渲染状态都归主线程所有，
    /// 而调用方可能在后台队列上等待。
    func captureFrame(frame: Float, width: Int, height: Int,
                      transparentBackground: Bool? = nil,
                      preferMSAA: Bool = false,
                      completion: @escaping (UIImage?) -> Void) {
        // 同步跳转省掉了每帧 async + 信号量的往返，
        // 那在 4K 下是导出耗时的大头。captureStill 本来就会
        // 阻塞到 GPU 完成，调用方天然是串行的。
        let work: () -> Void = { [weak self] in
            guard let self, let document = self.document else { completion(nil); return }
            document.renderFrame = max(0, min(document.duration, frame))
            self.captureStill(width: width, height: height,
                              transparentOverride: transparentBackground,
                              preferMSAA: preferMSAA,
                              completion: completion)
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.sync(execute: work) }
    }

    /// 视频导出用的帧捕获：返回紧凑排列的 BGRA 行，
    /// 而不是 UIImage，写入端可以整块 memcpy，
    /// 把像素缓冲池回收来的内容完全覆盖掉。
    func captureFrameRaw(frame: Float, width: Int, height: Int,
                         transparentBackground: Bool? = nil,
                         completion: @escaping ([UInt8]?, Int) -> Void) {
        let work: () -> Void = { [weak self] in
            guard let self, let document = self.document else { completion(nil, 0); return }
            document.renderFrame = max(0, min(document.duration, frame))
            self.captureStill(width: width, height: height,
                              transparentOverride: transparentBackground,
                              preferMSAA: false,
                              completion: { _ in },
                              bytesOut: { bytes, rowBytes in completion(bytes, rowBytes) })
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.sync(execute: work) }
    }

    func restoreFrame(_ frame: Float) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let document = self.document else { return }
            document.renderFrame = max(0, min(document.duration, frame))
            document.resetPhysics()
        }
    }

    /// 按指定像素尺寸离线渲染一帧 Metal。与旧的 drawable
    /// 回读不同，它和屏幕视口无关，
    /// 所以得到的是真正的高分辨率渲染，
    /// 而不是放大的截屏。
    func capturePhoto(scale: CGFloat = 1, completion: @escaping (UIImage?) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { completion(nil); return }
            let settings = self.document?.renderSettings
            let width = settings?.photoWidth ?? Int(1440 * max(1, scale))
            let height = settings?.photoHeight ?? Int(2560 * max(1, scale))
            self.captureStill(width: width, height: height, completion: completion)
        }
    }

    private func restorePhotoScale() {
        guard let previous = photoRestoreScale else { return }
        photoRestoreScale = nil
        renderScale = previous
        onRenderScaleChange?(previous)
    }

    /// 丢弃缓存的离屏渲染目标。导出开始时调用，
    /// 保证第一帧不会画进还留着
    /// 上一次导出尾巴的纹理。
    func resetCaptureTargets() {
        cachedCaptureTargets = nil
        cachedCaptureDepth = nil
    }

    /// 导出期间冻结屏幕上的视图，让 display link 停止
    /// 与离屏渲染抢 GPU。
    func setPreviewPaused(_ paused: Bool) {
        DispatchQueue.main.async { [weak self] in
            self?.view?.isPaused = paused
        }
    }

    /// 把 CVPixelBuffer 的 IOSurface 包成 Metal 纹理。直接渲染进去，
    /// 编码器就能原地读帧，4K 下每帧省掉 33 MB 回读
    /// 和 33 MB memcpy。
    func makeCaptureTexture(for pixelBuffer: CVPixelBuffer) -> MTLTexture? {
        guard let surface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() else {
            return nil
        }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0 else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm_srgb, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        return device.makeTexture(descriptor: descriptor, iosurface: surface, plane: 0)
    }

    /// 把一帧导出直接渲染进 `texture`。渲染环境搭不起来时返回 false，
    /// 调用方好退回
    /// 回读路径。
    @discardableResult
    func captureFrame(into texture: MTLTexture, frame: Float,
                      transparentBackground: Bool) -> Bool {
        var succeeded = false
        let work: () -> Void = { [weak self] in
            guard let self, let document = self.document else { return }
            document.renderFrame = max(0, min(document.duration, frame))
            self.captureStill(width: texture.width, height: texture.height,
                              transparentOverride: transparentBackground,
                              preferMSAA: false,
                              externalTarget: texture,
                              rendered: { succeeded = true },
                              completion: { _ in })
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.sync(execute: work) }
        return succeeded
    }

    private func captureStill(width requestedWidth: Int, height requestedHeight: Int,
                              transparentOverride: Bool? = nil,
                              preferMSAA: Bool = true,
                              externalTarget: MTLTexture? = nil,
                              rendered: (() -> Void)? = nil,
                              completion: @escaping (UIImage?) -> Void,
                              bytesOut: (([UInt8], Int) -> Void)? = nil) {
        reloadIfNeeded()
        guard let document, let mesh, let skeleton, let textures else {
            completion(nil)
            return
        }

        let width = max(64, min(4096, requestedWidth))
        let height = max(64, min(4096, requestedHeight))
        let model = document.model
        refreshMorphPositions(document: document, model: model,
                              frame: document.renderFrame, force: true)

        let animations = document.effectiveBoneAnimations(frame: document.renderFrame)
        let pose = skeleton.solve(animations: animations, model: model, ikEnabled: document.ikEnabled)
        currentPose = pose

        let aspect = Float(width) / Float(max(1, height))
        let eye: SIMD3<Float>
        let target: SIMD3<Float>
        let fovDegrees: Float
        if document.useCameraMotion, !document.activeCameraKeys.isEmpty,
           let cameraPose = VMDMotion.evaluateCamera(keys: document.activeCameraKeys,
                                                     frame: document.renderFrame) {
            eye = cameraPose.eye
            target = cameraPose.target
            fovDegrees = cameraPose.fovDegrees
        } else {
            eye = camera.eye
            target = camera.target
            fovDegrees = camera.fovDegrees
        }

        let radius = max(mesh.bounds.radius, 0.5)
        let near = max(0.02, min(camera.distance * 0.02, radius * 0.2))
        let far = max(radius * 8, camera.distance + radius * 6) + 50
        let viewMatrix = mmdLookAt(eye: eye, center: target, up: SIMD3<Float>(0, 1, 0))
        let projection = mmdPerspective(fovYRadians: mmdRadians(fovDegrees),
                                        aspect: aspect, near: near, far: far)

        let lightSettings = document.renderSettings
        let groundY = mesh.bounds.minPoint.y
        let gridSpacing = max(0.05, mesh.bounds.height / 20)
        var scene = makeSceneUniforms(renderSettings: lightSettings,
                                      viewProjection: projection * viewMatrix,
                                      view: viewMatrix,
                                      eye: eye,
                                      groundY: groundY,
                                      gridSpacing: gridSpacing,
                                      viewportWidth: Float(width),
                                      viewportHeight: Float(height))

        // 视频帧跳过 MSAA：4K 下 4× 是单项最大的 GPU 开销，
        // 编码器自己的滤波会掩掉差别。
        let sampleCount = externalTarget != nil ? 1 : (preferMSAA ? max(1, view?.sampleCount ?? 4) : 1)
        let targets: CaptureTargets
        if let externalTarget {
            // 视频导出路径：直接渲染进编码器的
            // CVPixelBuffer。没有 MSAA、没有回读、没有 memcpy。
            let depthTexture: MTLTexture
            if let cached = cachedCaptureDepth, cached.width == width, cached.height == height {
                depthTexture = cached.texture
            } else {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .depth32Float, width: width, height: height, mipmapped: false)
                descriptor.usage = .renderTarget
                descriptor.storageMode = .private
                guard let depth = device.makeTexture(descriptor: descriptor) else {
                    completion(nil)
                    return
                }
                cachedCaptureDepth = (width, height, depth)
                depthTexture = depth
            }
            targets = CaptureTargets(width: width, height: height, sampleCount: 1,
                                     resolve: externalTarget, msaa: nil, depth: depthTexture)
        } else if let cached = cachedCaptureTargets,
           cached.width == width, cached.height == height, cached.sampleCount == sampleCount {
            targets = cached
        } else {
            let colorDescriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm_srgb, width: width, height: height, mipmapped: false)
            colorDescriptor.usage = [.renderTarget, .shaderRead]
            colorDescriptor.storageMode = .shared
            let depthDescriptor = MTLTextureDescriptor()
            if sampleCount > 1 {
                depthDescriptor.textureType = .type2DMultisample
                depthDescriptor.sampleCount = sampleCount
            } else {
                depthDescriptor.textureType = .type2D
            }
            depthDescriptor.pixelFormat = .depth32Float
            depthDescriptor.width = width
            depthDescriptor.height = height
            depthDescriptor.usage = .renderTarget
            depthDescriptor.storageMode = .private

            guard let resolve = device.makeTexture(descriptor: colorDescriptor),
                  let depth = device.makeTexture(descriptor: depthDescriptor) else {
                completion(nil)
                return
            }
            var msaa: MTLTexture?
            if sampleCount > 1 {
                let msaaDescriptor = MTLTextureDescriptor()
                msaaDescriptor.textureType = .type2DMultisample
                msaaDescriptor.pixelFormat = .bgra8Unorm_srgb
                msaaDescriptor.width = width
                msaaDescriptor.height = height
                msaaDescriptor.sampleCount = sampleCount
                msaaDescriptor.usage = .renderTarget
                msaaDescriptor.storageMode = .private
                guard let texture = device.makeTexture(descriptor: msaaDescriptor) else {
                    completion(nil)
                    return
                }
                msaa = texture
            }
            targets = CaptureTargets(width: width, height: height, sampleCount: sampleCount,
                                     resolve: resolve, msaa: msaa, depth: depth)
            cachedCaptureTargets = targets
        }
        let resolveTexture = targets.resolve
        let msaaColor = targets.msaa
        let depthTexture = targets.depth

        let pass = MTLRenderPassDescriptor()
        if sampleCount > 1 {
            pass.colorAttachments[0].texture = msaaColor
            pass.colorAttachments[0].resolveTexture = resolveTexture
            pass.colorAttachments[0].storeAction = .multisampleResolve
        } else {
            pass.colorAttachments[0].texture = resolveTexture
            pass.colorAttachments[0].storeAction = .store
        }
        pass.colorAttachments[0].loadAction = .clear
        let transparent = transparentOverride ?? lightSettings.photoTransparentBackground
        if transparent {
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        } else {
            pass.colorAttachments[0].clearColor = MTLClearColor(
                red: Double(lightSettings.backgroundColor.x),
                green: Double(lightSettings.backgroundColor.y),
                blue: Double(lightSettings.backgroundColor.z), alpha: 1)
        }
        pass.depthAttachment.texture = depthTexture
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1.0
        pass.depthAttachment.storeAction = .dontCare

        guard let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            completion(nil)
            return
        }

        encoder.setViewport(MTLViewport(originX: 0, originY: 0,
                                        width: Double(width), height: Double(height),
                                        znear: 0, zfar: 1))
        encoder.setCullMode(.none)
        encoder.setFrontFacing(mesh.frontWinding)
        encoder.setTriangleFillMode(.fill)

        if !transparent {
            drawBackdrop(encoder: encoder, settings: lightSettings, aspect: aspect, document: document)
        }

        if lightSettings.photoIncludeGrid, let gridBuffer, gridVertexCount > 0 {
            encoder.setRenderPipelineState(gridPipeline)
            encoder.setDepthStencilState(overlayDepthState)
            encoder.setVertexBuffer(gridBuffer, offset: 0, index: 0)
            setScene(scene, encoder: encoder, vertexIndex: 1)
            var sceneForFragment = scene
            encoder.setFragmentBytes(&sceneForFragment, length: MemoryLayout<MMDSceneUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: gridVertexCount)
        }
        encoder.setTriangleFillMode(lightSettings.renderMode == .wireframe ? .lines : .fill)

        if lightSettings.showGroundShadow,
           let groundShadowBuffer, groundShadowVertexCount > 0 {
            encoder.setRenderPipelineState(contactShadowPipeline)
            encoder.setDepthStencilState(shadowDepthState)
            encoder.setVertexBuffer(groundShadowBuffer, offset: 0, index: 0)
            setScene(scene, encoder: encoder, vertexIndex: 1)
            encoder.setCullMode(.none)
            encoder.setTriangleFillMode(.fill)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0,
                                   vertexCount: groundShadowVertexCount)
            encoder.setTriangleFillMode(lightSettings.renderMode == .wireframe ? .lines : .fill)
        }

        // 材质分三档绘制，同档内部保持 PMX 声明顺序：
        // 普通不透明 → 内衬（裙内 / 带内 / 裏地）→ 半透明。
        //
        // 内衬单独排后，是为了让它在和外层完全重合时判负（深度测试用严格小于，
        // 谁先写谁留）。内衬真正露出来的地方没有外层挡着，照样会画出来。
        // 半透明不写深度：同一处常叠着好几层薄纱，写深度会让后画的层被前一层
        // 挡掉，只剩最里面那层可见。
        bindMeshBuffers(encoder, mesh: mesh)
        setScene(scene, encoder: encoder, vertexIndex: 6)
        if let paletteBuffer = updatePaletteBuffer(pose.palettes) {
            encoder.setVertexBuffer(paletteBuffer, offset: 0, index: 7)
        }
        encoder.setFragmentBytes(&scene, length: MemoryLayout<MMDSceneUniforms>.stride, index: 0)

        let drawOrder = orderedSubMeshes(mesh, model: model, document: document)

        // 状态只在真正改变时切换，避免上百条材质反复重设管线。
        var drawnTranslucent: Bool?
        var drawnLining: Bool?

        for submesh in drawOrder {
            let materialIndex = submesh.materialIndex
            guard document.materialSettings.indices.contains(materialIndex) else { continue }
            let settings = document.materialSettings[materialIndex]
            // 几乎全透明的材质即使标记为「显示」也画不出像素，跳过省填充率。
            guard settings.visible, settings.diffuse.w > 0.002 else { continue }

            let translucent = settings.diffuse.w < 0.999
            let lining = !translucent && Self.isLiningMaterial(model.materials[materialIndex])
            if drawnTranslucent != translucent || drawnLining != lining {
                encoder.setRenderPipelineState(translucent ? meshTransparentPipeline : meshOpaquePipeline)
                encoder.setDepthStencilState(translucent ? overlayDepthState
                                                : (lining ? liningDepthState : opaqueDepthState))
                encoder.setDepthBias(lining ? Self.liningDepthBias : 0,
                                     slopeScale: lining ? 1 : 0, clamp: 0)
                drawnTranslucent = translucent
                drawnLining = lining
            }

            let material = model.materials[materialIndex]
            let baseTexture = (settings.useTexture && material.textureIndex >= 0)
                ? textures.embeddedOrFallback(index: material.textureIndex, model: model,
                                              baseDirectory: baseDirectory, fallbackRoot: fallbackRoot)
                : textures.whiteTexture
            let sphereTexture = (material.sphereIndex >= 0 && settings.sphereMode != 0)
                ? textures.embeddedOrFallback(index: material.sphereIndex, model: model,
                                              baseDirectory: baseDirectory, fallbackRoot: fallbackRoot)
                : textures.whiteTexture
            let toonTexture = textures.toonTexture(for: material, model: model,
                                                   baseDirectory: baseDirectory, fallbackRoot: fallbackRoot)
            encoder.setFragmentTexture(baseTexture, index: 0)
            encoder.setFragmentTexture(sphereTexture, index: 1)
            encoder.setFragmentTexture(toonTexture, index: 2)
            var uniforms = makeMaterialUniforms(document: document, materialIndex: materialIndex,
                                                transparent: translucent, flags: 0,
                                                texturePresent: settings.useTexture && material.textureIndex >= 0,
                                                spherePresent: material.sphereIndex >= 0 && settings.sphereMode != 0,
                                                toonPresent: settings.useToon)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MMDMaterialUniforms>.stride, index: 1)
            encoder.setCullMode(settings.doubleSided ? .none : .back)
            encoder.drawIndexedPrimitives(type: .triangle,
                                          indexCount: submesh.indexCount,
                                          indexType: .uint32,
                                          indexBuffer: mesh.indexBuffer,
                                          indexBufferOffset: submesh.indexBufferOffset)
        }
        // 内衬的深度偏移是逐材质设的，这里复位，别让它带到叠加层和描边上。
        encoder.setDepthBias(0, slopeScale: 0, clamp: 0)

        if lightSettings.edgesEnabled, lightSettings.renderMode.usesEdges {
            encoder.setRenderPipelineState(edgePipeline)
            encoder.setDepthStencilState(overlayDepthState)
            encoder.setDepthBias(0.0006, slopeScale: 1.2, clamp: 0)
            bindMeshBuffers(encoder, mesh: mesh)
            setScene(scene, encoder: encoder, vertexIndex: 6)
            // 描边着色器把 palette 声明在 slot 8、SDEF 声明在 9，
            // 与主体 pass 相反。bindMeshBuffers 把 SDEF 放在 8，
            // 所以两个槽都要重新指向，否则外壳会把
            // 蒙皮元数据当成 4x4 骨骼矩阵读，直接炸开。
            if let paletteBuffer = updatePaletteBuffer(pose.palettes) {
                encoder.setVertexBuffer(paletteBuffer, offset: 0, index: 8)
            }
            encoder.setVertexBuffer(mesh.sdefBuffer, offset: 0, index: 9)
            var edgeScene = scene
            encoder.setFragmentBytes(&edgeScene, length: MemoryLayout<MMDSceneUniforms>.stride, index: 1)
            encoder.setCullMode(.front)
            for submesh in mesh.subMeshes {
                let materialIndex = submesh.materialIndex
                guard document.materialSettings.indices.contains(materialIndex) else { continue }
                let settings = document.materialSettings[materialIndex]
                let material = model.materials[materialIndex]
                // 半透明与内衬不描边：薄纱描黑边会像一圈脏影子，内衬的边
                // 还会从外裙下面露出来。
                guard settings.visible, settings.hasEdge, settings.edgeSize > 0,
                      settings.diffuse.w >= 0.999,
                      !Self.isLiningMaterial(material) else { continue }
                let hasTexture = settings.useTexture && material.textureIndex >= 0
                let baseTexture = hasTexture
                    ? textures.embeddedOrFallback(index: material.textureIndex, model: model,
                                                  baseDirectory: baseDirectory, fallbackRoot: fallbackRoot)
                    : textures.whiteTexture
                encoder.setFragmentTexture(baseTexture, index: 0)
                var uniforms = makeMaterialUniforms(document: document, materialIndex: materialIndex,
                                                    transparent: false, flags: 0,
                                                    texturePresent: hasTexture, spherePresent: false,
                                                    toonPresent: false)
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<MMDMaterialUniforms>.stride, index: 7)
                encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MMDMaterialUniforms>.stride, index: 0)
                encoder.drawIndexedPrimitives(type: .triangle,
                                              indexCount: submesh.indexCount,
                                              indexType: .uint32,
                                              indexBuffer: mesh.indexBuffer,
                                              indexBufferOffset: submesh.indexBufferOffset)
            }
            encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
        }

        encodeAttachments(encoder, scene: scene, document: document,
                          characterSkeleton: skeleton, characterPose: pose)

        if lightSettings.photoIncludeBones,
           lightSettings.showBones || document.renderSettings.showRigidBodies
            || document.renderSettings.showPhysicsColliders {
            buildBoneOverlay(document: document, model: model, pose: pose)
            if let overlayBuffer, overlayCapacity > 0 {
                encoder.setRenderPipelineState(overlayPipeline)
                encoder.setDepthStencilState(overlayDepthState)
                encoder.setVertexBuffer(overlayBuffer, offset: 0, index: 0)
                setScene(scene, encoder: encoder, vertexIndex: 1)
                encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: overlayCapacity)
            }
        }

        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        if externalTarget != nil {
            rendered?()
            completion(nil)
            return
        }

        let rowBytes = width * 4
        if captureBytesScratch.count != rowBytes * height {
            captureBytesScratch = [UInt8](repeating: 0, count: rowBytes * height)
        }
        captureBytesScratch.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            resolveTexture.getBytes(base,
                                    bytesPerRow: rowBytes,
                                    from: MTLRegionMake2D(0, 0, width, height),
                                    mipmapLevel: 0)
        }
        // 导出要原始 BGRA 行，好直接拷进 CVPixelBuffer。
        // 跳过 CGImage 往返，每帧少一次完整拷贝，
        // 更重要的是把 Core Graphics 合成移出这条路径 ——
        // 它以前会让第一帧被后面每一帧
        // 盖住。
        if let bytesOut {
            bytesOut(captureBytesScratch, rowBytes)
            completion(nil)
            return
        }
        let data = Data(captureBytesScratch)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: height,
                                  bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: rowBytes, space: colorSpace,
                                  bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                                  provider: provider, decode: nil,
                                  shouldInterpolate: true, intent: .defaultIntent) else {
            completion(nil)
            return
        }
        MMDLog.shared.info("Offscreen render: \(width)x\(height), transparent=\(transparent)",
                           category: "Render")
        completion(UIImage(cgImage: image, scale: 1, orientation: .up))
    }

    /// 启动引擎录制用的逐帧捕获。回调在
    /// 非主线程、以紧凑 BGRA 行交付。
    func setEngineCaptureHandler(_ handler: ((Data, Int, Int, Int) -> Void)?) {
        engineCaptureHandler = handler
        lastEngineCaptureTime = 0
    }

    /// 画布变换手柄用的单指场景编辑。
    func transformSelection(deltaX: Float, deltaY: Float) {
        guard let document else { return }
        if abs(deltaX) + abs(deltaY) < 0.0001 { return }
        let height = max(160, Float(view?.bounds.height ?? 700))
        let worldPerPoint = 2 * camera.distance * tanf(mmdRadians(camera.fovDegrees) * 0.5) / height
        let right = SIMD3<Float>(cosf(camera.yaw), 0, -sinf(camera.yaw))
        let up = SIMD3<Float>(0, 1, 0)

        func translation() -> SIMD3<Float> {
            switch document.transformAxis {
            case .free: return right * deltaX * worldPerPoint + up * (-deltaY * worldPerPoint)
            case .x: return SIMD3<Float>(deltaX * worldPerPoint, 0, 0)
            case .y: return SIMD3<Float>(0, -deltaY * worldPerPoint, 0)
            case .z: return SIMD3<Float>(0, 0, deltaX * worldPerPoint)
            }
        }

        if let id = document.selectedAttachmentID {
            document.updateAttachment(id: id) { attachment in
                switch document.transformMode {
                case .translate:
                    attachment.position += translation()
                case .rotate:
                    switch document.transformAxis {
                    case .free:
                        attachment.rotation.y += deltaX * 0.45
                        attachment.rotation.x += deltaY * 0.45
                    case .x: attachment.rotation.x += deltaX * 0.45
                    case .y: attachment.rotation.y += deltaX * 0.45
                    case .z: attachment.rotation.z += deltaX * 0.45
                    }
                case .scale:
                    let factor = max(0.90, min(1.10, expf((deltaX - deltaY) * 0.006)))
                    switch document.transformAxis {
                    case .free: attachment.scale = simd_max(SIMD3<Float>(0.02, 0.02, 0.02), attachment.scale * factor)
                    case .x: attachment.scale.x = max(0.02, attachment.scale.x * factor)
                    case .y: attachment.scale.y = max(0.02, attachment.scale.y * factor)
                    case .z: attachment.scale.z = max(0.02, attachment.scale.z * factor)
                    }
                }
            }
            return
        }

        if let id = document.selectedLightID,
           let index = document.renderSettings.lights.firstIndex(where: { $0.id == id }) {
            let kind = document.renderSettings.lights[index].kind
            if document.transformMode == .translate, kind != .sun {
                document.renderSettings.lights[index].position += translation()
            } else {
                var direction = document.renderSettings.lights[index].direction
                if simd_length(direction) < 0.001 { direction = SIMD3<Float>(0, 1, 0) }
                let angle = mmdRadians(deltaX * 0.6)
                let axis: SIMD3<Float>
                switch document.transformAxis {
                case .x: axis = SIMD3<Float>(1, 0, 0)
                case .y: axis = SIMD3<Float>(0, 1, 0)
                case .z: axis = SIMD3<Float>(0, 0, 1)
                case .free: axis = simd_normalize(SIMD3<Float>(deltaY, deltaX, 0.2))
                }
                let rotated = simd_quatf(angle: angle, axis: axis).act(simd_normalize(direction))
                document.renderSettings.lights[index].direction = rotated
            }
            return
        }

        let bone = document.selectedBoneIndex
        guard document.model.bones.indices.contains(bone) else { return }
        if document.transformMode == .translate {
            let move = translation()
            document.boneOffsets[bone] = (document.boneOffsets[bone] ?? .zero) + move
        } else if document.transformMode == .rotate {
            let axisValue = deltaX * 0.45
            var value = document.boneRotations[bone] ?? .zero
            switch document.transformAxis {
            case .free:
                value.x += deltaY * 0.45
                value.y += axisValue
            case .x: value.x += axisValue
            case .y: value.y += axisValue
            case .z: value.z += axisValue
            }
            document.setBoneRotation(index: bone, degrees: value)
        }
    }

    // MARK: - 相机控制

    func resetCamera() {
        if let mesh { camera.fit(bounds: mesh.bounds) }
        document?.useCameraMotion = false
    }

    /// 画布相机面板用的预设。它们总会切回手动相机，
    /// 免得 VMD 相机轨道压过视角。
    func applyCameraPreset(_ preset: String) {
        guard let mesh else { return }
        let radius = max(mesh.bounds.radius, 0.5)
        var next = camera
        switch preset {
        case "front":
            next.yaw = 0
            next.pitch = 0.1
            next.distance = max(radius * 4.2, 4)
            next.fovDegrees = 30
        case "back":
            next.yaw = .pi
            next.pitch = 0.1
            next.distance = max(radius * 4.2, 4)
            next.fovDegrees = 30
        case "left":
            next.yaw = -.pi / 2
            next.pitch = 0.1
            next.distance = max(radius * 4.2, 4)
            next.fovDegrees = 30
        case "right":
            next.yaw = .pi / 2
            next.pitch = 0.1
            next.distance = max(radius * 4.2, 4)
            next.fovDegrees = 30
        case "top":
            next.yaw = 0
            next.pitch = 1.2
            next.distance = max(radius * 4.6, 4)
            next.fovDegrees = 30
        case "close":
            next.distance = max(radius * 2.2, 2)
            next.fovDegrees = 28
        case "wide":
            next.distance = max(radius * 4.8, 4)
            next.fovDegrees = 48
        default:
            return
        }
        camera = next
        document?.useCameraMotion = false
    }

    func orbitCamera(deltaX: Float, deltaY: Float) {
        document?.useCameraMotion = false
        let width = Float(view?.bounds.width ?? 390)
        let height = Float(view?.bounds.height ?? 700)
        camera.orbit(deltaX: deltaX, deltaY: deltaY,
                     viewportWidth: width, viewportHeight: height)
    }

    func panCamera(deltaX: Float, deltaY: Float) {
        document?.useCameraMotion = false
        let width = Float(view?.bounds.width ?? 390)
        let height = Float(view?.bounds.height ?? 700)
        camera.pan(deltaX: deltaX, deltaY: deltaY,
                  viewportWidth: width, viewportHeight: height)
    }

    func zoomCamera(scale: Float) {
        document?.useCameraMotion = false
        camera.zoom(scale: scale)
    }

    func setCameraFOV(_ fov: Float) {
        document?.useCameraMotion = false
        camera.fovDegrees = max(12, min(90, fov))
    }

    func setCameraDistance(_ distance: Float) {
        document?.useCameraMotion = false
        camera.distance = max(0.5, min(200, distance))
    }

    func setAutoOrbit(_ enabled: Bool) {
        document?.useCameraMotion = false
        autoOrbitEnabled = enabled
        lastAutoOrbitTime = 0
    }

    // MARK: - 帧准备

    private func refreshMorphPositions(document: MMDModelDocument, model: PMXModel,
                                       frame: Float, force: Bool = false) {
        guard let mesh, !basePositions.isEmpty,
              morphedPositions.count == basePositions.count else { return }
        let weights = document.effectiveMorphWeights(frame: frame)
        if !force, weights.count == lastMorphWeights.count {
            var same = true
            for index in weights.indices where abs(weights[index] - lastMorphWeights[index]) > 0.0005 {
                same = false
                break
            }
            if same { return }
        }
        guard !model.morphs.isEmpty else {
            if mesh.vertexCount == basePositions.count {
                mesh.updatePositions(basePositions)
            }
            lastMorphWeights = weights
            return
        }

        // 组 Morph 传播与 MMDMorphController.resolvedWeights 完全一致，
        // 但写进复用缓冲，表情滑杆因此不会
        // 每一遍都新建一个 Float 数组。
        if resolvedWeightsScratch.count != model.morphs.count
            || groupAdditionsScratch.count != model.morphs.count {
            resolvedWeightsScratch = [Float](repeating: 0, count: model.morphs.count)
            groupAdditionsScratch = [Float](repeating: 0, count: model.morphs.count)
        }
        for index in resolvedWeightsScratch.indices {
            resolvedWeightsScratch[index] = index < weights.count ? weights[index] : 0
            groupAdditionsScratch[index] = 0
        }
        for _ in 0..<3 {
            var changed = false
            for (index, morph) in model.morphs.enumerated()
            where morph.isGroup && abs(resolvedWeightsScratch[index]) > 0.0001 {
                let base = resolvedWeightsScratch[index]
                for item in morph.groupItems {
                    guard item.morphIndex >= 0, item.morphIndex < groupAdditionsScratch.count else { continue }
                    groupAdditionsScratch[item.morphIndex] += base * item.ratio
                }
            }
            for index in resolvedWeightsScratch.indices where abs(groupAdditionsScratch[index]) > 0.00001 {
                resolvedWeightsScratch[index] += groupAdditionsScratch[index]
                groupAdditionsScratch[index] = 0
                changed = true
            }
            if !changed { break }
            for index in groupAdditionsScratch.indices where groupAdditionsScratch[index] != 0 {
                groupAdditionsScratch[index] = 0
            }
        }

        let count = morphedPositions.count
        morphedPositions.withUnsafeMutableBufferPointer { destination in
            basePositions.withUnsafeBufferPointer { source in
                if let dst = destination.baseAddress, let src = source.baseAddress {
                    dst.update(from: src, count: count)
                }
            }
        }
        for (morphIndex, morph) in model.morphs.enumerated() where morph.isVertex {
            guard morphIndex < resolvedWeightsScratch.count else { continue }
            let weight = resolvedWeightsScratch[morphIndex]
            guard abs(weight) > 0.00001 else { continue }
            for offset in morph.vertexOffsets {
                let vertexIndex = offset.vertexIndex
                guard vertexIndex >= 0, vertexIndex < count else { continue }
                morphedPositions[vertexIndex] += offset.offset * weight
            }
        }
        mesh.updatePositions(morphedPositions)
        lastMorphWeights = weights
    }

    // MARK: - 统一的场景 uniform 规则

    /// 实时画布与离线导出共用同一份场景 uniform 组装规则。
    ///
    /// 之前两条路径各写一遍光源、环境、调色与风格参数，改一处漏一处，
    /// 表现就是「画布正常、保存出来颜色不一样」。这里收拢成唯一入口：
    /// 调用方只决定矩阵、视口与地面高度，其余全部由此计算。
    private func makeSceneUniforms(renderSettings: MMDRenderSettings,
                                   viewProjection: simd_float4x4,
                                   view: simd_float4x4,
                                   eye: SIMD3<Float>,
                                   groundY: Float,
                                   gridSpacing: Float,
                                   viewportWidth: Float,
                                   viewportHeight: Float) -> MMDSceneUniforms {
        var scene = MMDSceneUniforms()
        scene.viewProjection = viewProjection
        scene.view = view
        scene.model = matrix_identity_float4x4
        scene.normalMatrix = matrix_identity_float4x4

        let profile = renderSettings.style.profile
        let tuning = renderSettings.tuning

        let activeLights = Array(renderSettings.lights.filter(\.enabled).prefix(8))
        var lightUniforms = activeLights.map { $0.uniform }
        while lightUniforms.count < 8 { lightUniforms.append(.zero) }
        scene.lights = (lightUniforms[0], lightUniforms[1], lightUniforms[2], lightUniforms[3],
                        lightUniforms[4], lightUniforms[5], lightUniforms[6], lightUniforms[7])
        scene.lightCount = SIMD4<Float>(Float(activeLights.count),
                                        clamp(renderSettings.lightAmbient, 0.05, 1.0),
                                        clamp(renderSettings.exposure, 0.5, 2.0),
                                        max(2.0, min(5.0, renderSettings.style.toonSteps)))
        if let firstSun = renderSettings.lights.first(where: { $0.kind == .sun && $0.enabled }) {
            let direction = simd_length(firstSun.direction) > 0.0001
                ? simd_normalize(firstSun.direction)
                : SIMD3<Float>(0.4, 0.8, 0.5)
            scene.lightDirection = SIMD4<Float>(direction.x, direction.y, direction.z, 0)
            scene.lightColor = SIMD4<Float>(firstSun.color.x * firstSun.intensity,
                                            firstSun.color.y * firstSun.intensity,
                                            firstSun.color.z * firstSun.intensity, 1)
        } else {
            let intensity = clamp(renderSettings.lightIntensity, 0.2, 2)
            scene.lightDirection = SIMD4<Float>(0.4, 0.8, 0.5, 0)
            scene.lightColor = SIMD4<Float>(0.95 * intensity, 0.95 * intensity, 1.0 * intensity, 1)
        }
        // ambientColor.a 在着色器里当作整体饱和度使用。
        scene.ambientColor = SIMD4<Float>(profile.ambientColor.x, profile.ambientColor.y,
                                          profile.ambientColor.z,
                                          clamp(renderSettings.saturation, 0.4, 2.0))
        scene.lightParams = SIMD4<Float>(clamp(renderSettings.lightAmbient, 0.05, 1.0),
                                         clamp(renderSettings.lightFill, 0.0, 1.0),
                                         clamp(renderSettings.lightRim, 0.0, 1.0),
                                         clamp(renderSettings.exposure, 0.5, 2.0))
        scene.cameraPosition = SIMD4<Float>(eye.x, eye.y, eye.z, 1)
        scene.params = SIMD4<Float>(groundY + 0.002, gridSpacing,
                                    renderSettings.edgeScale, renderSettings.style.index)
        scene.viewportSize = SIMD4<Float>(max(1, viewportWidth), max(1, viewportHeight), 0, 0)
        scene.gradeParams = SIMD4<Float>(clamp(renderSettings.contrast, 0.70, 1.60),
                                         clamp(renderSettings.bloom, 0.0, 2.0),
                                         clamp(renderSettings.vignette, 0.0, 1.4),
                                         clamp(renderSettings.reflection, 0.0, 2.0))
        scene.toonParams = SIMD4<Float>(clamp(renderSettings.toonSoftness, 0.0, 0.45),
                                        clamp(renderSettings.toonShadowLift, 0.0, 1.0),
                                        clamp(renderSettings.toonRim, 0.0, 1.0), 0)
        scene.toonShadowTint = renderSettings.toonShadowTint
        scene.worldParams = SIMD4<Float>(max(0, renderSettings.worldScattering),
                                         max(0, renderSettings.worldIntensity), 0, 0)
        scene.worldSkyColor = renderSettings.worldSkyColor
        scene.worldGroundColor = renderSettings.worldGroundColor
        scene.renderParams = SIMD4<Float>(clamp(renderSettings.outlineWidth, 0.5, 6.0),
                                          clamp(renderSettings.specularStrength, 0.0, 2.0),
                                          clamp(renderSettings.skinScatter, 0.0, 1.0),
                                          renderSettings.useSDEFSkinning ? 1 : 0)

        // 风格化光效：把当前画风的轮廓光、高光阈值、色调映射、
        // 描边与后期参数打包给着色器。
        scene.styleLight = SIMD4<Float>(max(0.5, tuning.rimPower),
                                        clamp(tuning.specularThreshold, 0.05, 0.95),
                                        max(0.25, tuning.specularPowerScale),
                                        max(0.0, tuning.hairHighlight))
        scene.styleRimColor = profile.rimTint
        scene.styleSecondRim = profile.secondRimTint
        scene.stylePost = SIMD4<Float>(clamp(tuning.bloomThreshold, 0.20, 1.20),
                                       clamp(tuning.toneCurve, 0, 3),
                                       clamp(tuning.highlightTint, 0.0, 0.5), 0)
        scene.styleOutline = SIMD4<Float>(1.0,
                                          clamp(tuning.outlineColorStrength, 0.0, 1.0),
                                          clamp(tuning.outlineOpacity, 0.0, 1.0), 0)
        return scene
    }

    private func clamp(_ value: Float, _ lower: Float, _ upper: Float) -> Float {
        max(lower, min(upper, value))
    }

    private func makeMaterialUniforms(document: MMDModelDocument, materialIndex: Int,
                                      transparent: Bool, flags: UInt32,
                                      texturePresent: Bool, spherePresent: Bool,
                                      toonPresent: Bool) -> MMDMaterialUniforms {
        let material = document.model.materials[materialIndex]
        let settings = document.materialSettings.indices.contains(materialIndex)
            ? document.materialSettings[materialIndex]
            : MMDMaterialSettings(material: material, index: materialIndex)
        return makeMaterialUniforms(renderSettings: document.renderSettings,
                                    material: material, settings: settings,
                                    transparent: transparent, flags: flags,
                                    texturePresent: texturePresent, spherePresent: spherePresent,
                                    toonPresent: toonPresent)
    }

    private func makeMaterialUniforms(renderSettings: MMDRenderSettings,
                                      material: PMXMaterial, settings: MMDMaterialSettings,
                                      transparent: Bool, flags: UInt32,
                                      texturePresent: Bool, spherePresent: Bool,
                                      toonPresent: Bool) -> MMDMaterialUniforms {
        var uniforms = MMDMaterialUniforms()
        uniforms.diffuse = settings.diffuse
        uniforms.specular = SIMD4<Float>(material.specular.x * settings.diffuse.x,
                                        material.specular.y * settings.diffuse.y,
                                        material.specular.z * settings.diffuse.z,
                                        max(1, material.specularPower))
        uniforms.ambient = SIMD4<Float>(material.ambient.x, material.ambient.y, material.ambient.z * settings.diffuse.z, 1)
        uniforms.edgeColor = settings.edgeColor
        uniforms.sphereTint = SIMD4<Float>(1, 1, 1, 1)
        uniforms.edgeSize = max(0, settings.edgeSize) * renderSettings.edgeScale
        uniforms.alphaTest = transparent ? 0.0 : (texturePresent ? 0.35 : 0.03)
        uniforms.sphereMode = Int32(settings.sphereMode)
        let effectiveRenderMode: MMDRenderMode = renderSettings.toonEnabled
            ? renderSettings.renderMode : .realistic
        uniforms.renderMode = effectiveRenderMode.index

        // 材质大类：名字识别 + 手工覆盖。它决定皮肤透光、头发双段高光、
        // 金属反射、描边粗细与阴影软硬。PMX 没有类型字段，名字是唯一信号。
        let materialClass: MMDMaterialClass
        if settings.materialClassRaw > 0,
           let override = MMDMaterialClass(rawValue: settings.materialClassRaw - 1) {
            materialClass = override
        } else {
            materialClass = MMDMaterialClass.classify(material: material,
                                                      isLining: Self.isLiningMaterial(material))
        }
        let rule = MMDStyleResolver.resolve(style: renderSettings.style,
                                            renderSettings: renderSettings,
                                            materialClass: materialClass,
                                            settings: settings)
        uniforms.styleRamp = rule.ramp
        uniforms.styleShadow = rule.shadow
        uniforms.styleSpecularRim = rule.specularRim
        uniforms.styleMaterial = rule.material
        uniforms.toonControl = SIMD4<Float>(1.0,
                                            materialClass == .metal ? 1.0 : 0.0,
                                            materialClass == .skin ? 1.0 : 0.0,
                                            1.0)

        var materialFlags: UInt32 = flags
        if texturePresent { materialFlags |= 1 }
        if spherePresent && settings.sphereMode != 0 { materialFlags |= 2 }
        if toonPresent && settings.useToon && effectiveRenderMode == .toon { materialFlags |= 4 }
        if settings.doubleSided { materialFlags |= 8 }
        if !transparent { materialFlags |= 16 }
        uniforms.flags = materialFlags
        return uniforms
    }

    private func bindMeshBuffers(_ encoder: MTLRenderCommandEncoder, mesh: MMDMesh) {
        encoder.setVertexBuffer(mesh.positionsBuffer, offset: 0, index: 0)
        encoder.setVertexBuffer(mesh.normalsBuffer, offset: 0, index: 1)
        encoder.setVertexBuffer(mesh.uvsBuffer, offset: 0, index: 2)
        encoder.setVertexBuffer(mesh.boneIndicesBuffer, offset: 0, index: 3)
        encoder.setVertexBuffer(mesh.weightsBuffer, offset: 0, index: 4)
        encoder.setVertexBuffer(mesh.edgeScalesBuffer, offset: 0, index: 5)
        encoder.setVertexBuffer(mesh.sdefBuffer, offset: 0, index: 8)
    }

    private func setScene(_ scene: MMDSceneUniforms, encoder: MTLRenderCommandEncoder, vertexIndex: Int) {
        var uniforms = scene
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<MMDSceneUniforms>.stride, index: vertexIndex)
    }

    private func setMaterial(_ material: MMDMaterialUniforms, encoder: MTLRenderCommandEncoder, index: Int) {
        var uniforms = material
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<MMDMaterialUniforms>.stride, index: index)
    }

    /// 把导入的武器/挂件当作独立 PMX 网格绘制。绑定的挂件
    /// 跟随所选角色骨骼的静止→当前增量，
    /// 同时保留自己可编辑的世界变换。
    @discardableResult
    private func encodeAttachments(_ encoder: MTLRenderCommandEncoder,
                                   scene baseScene: MMDSceneUniforms,
                                   document: MMDModelDocument,
                                   characterSkeleton: MMDSkeleton,
                                   characterPose: MMDSkeletonPose) -> (draws: Int, triangles: Int) {
        guard let textures, !document.attachments.isEmpty else { return (0, 0) }
        var draws = 0
        var triangles = 0

        for attachment in document.attachments where attachment.visible {
            guard let item = attachmentItems[attachment.id] else { continue }
            var modelMatrix = attachment.transformMatrix
            if let bone = attachment.boundBoneIndex,
               characterPose.worldMatrices.indices.contains(bone),
               characterSkeleton.restWorld.indices.contains(bone) {
                let delta = characterPose.worldMatrices[bone] * simd_inverse(characterSkeleton.restWorld[bone])
                modelMatrix = delta * modelMatrix
            }
            var scene = baseScene
            scene.model = modelMatrix
            scene.normalMatrix = simd_inverse(modelMatrix).transpose
            let centerBone = document.humanoidBindings[.center] ?? -1
            var driveRotation: simd_quatf?
            if centerBone >= 0,
               characterPose.worldMatrices.indices.contains(centerBone),
               characterSkeleton.restWorld.indices.contains(centerBone) {
                let delta = characterPose.worldMatrices[centerBone] * simd_inverse(characterSkeleton.restWorld[centerBone])
                driveRotation = quatFromRotationMatrix(simd_float3x3(
                    SIMD3<Float>(delta.columns.0.x, delta.columns.0.y, delta.columns.0.z),
                    SIMD3<Float>(delta.columns.1.x, delta.columns.1.y, delta.columns.1.z),
                    SIMD3<Float>(delta.columns.2.x, delta.columns.2.y, delta.columns.2.z)))
            }
            let attachmentAnimations = item.physics.apply(
                animations: [:], model: item.model,
                settings: document.physicsSettings,
                time: Double(document.currentFrame / max(1, document.frameRate)),
                driveRotation: driveRotation)
            let pose = item.skeleton.solve(animations: attachmentAnimations, model: item.model)
            let palettes = pose.palettes
            if item.paletteBuffer == nil || item.paletteCapacity < palettes.count {
                item.paletteCapacity = palettes.count
                item.paletteBuffer = device.makeBuffer(length: MemoryLayout<simd_float4x4>.stride * max(1, palettes.count),
                                                       options: .storageModeShared)
            }
            if let buffer = item.paletteBuffer, !palettes.isEmpty {
                let pointer = buffer.contents().bindMemory(to: simd_float4x4.self, capacity: palettes.count)
                for index in palettes.indices { pointer[index] = palettes[index] }
            }

            bindMeshBuffers(encoder, mesh: item.mesh)
            setScene(scene, encoder: encoder, vertexIndex: 6)
            var fragmentScene = scene
            encoder.setFragmentBytes(&fragmentScene, length: MemoryLayout<MMDSceneUniforms>.stride, index: 0)
            encoder.setFrontFacing(item.mesh.frontWinding)

            for transparentPass in [false, true] {
                encoder.setRenderPipelineState(transparentPass ? meshTransparentPipeline : meshOpaquePipeline)
                encoder.setDepthStencilState(transparentPass ? overlayDepthState : opaqueDepthState)
                if let palette = item.paletteBuffer {
                    encoder.setVertexBuffer(palette, offset: 0, index: 7)
                }
                for submesh in item.mesh.subMeshes {
                    let materialIndex = submesh.materialIndex
                    guard item.model.materials.indices.contains(materialIndex),
                          item.materialSettings.indices.contains(materialIndex) else { continue }
                    let material = item.model.materials[materialIndex]
                    let settings = item.materialSettings[materialIndex]
                    guard settings.visible, (settings.diffuse.w < 0.999) == transparentPass else { continue }
                    let hasTexture = settings.useTexture && material.textureIndex >= 0
                    let hasSphere = material.sphereIndex >= 0 && settings.sphereMode != 0
                    let baseTexture = hasTexture
                        ? textures.embeddedOrFallback(index: material.textureIndex, model: item.model,
                                                     baseDirectory: item.baseDirectory, fallbackRoot: item.fallbackRoot)
                        : textures.whiteTexture
                    let sphereTexture = hasSphere
                        ? textures.embeddedOrFallback(index: material.sphereIndex, model: item.model,
                                                     baseDirectory: item.baseDirectory, fallbackRoot: item.fallbackRoot)
                        : textures.whiteTexture
                    let toonTexture = textures.toonTexture(for: material, model: item.model,
                                                           baseDirectory: item.baseDirectory, fallbackRoot: item.fallbackRoot)
                    encoder.setFragmentTexture(baseTexture, index: 0)
                    encoder.setFragmentTexture(sphereTexture, index: 1)
                    encoder.setFragmentTexture(toonTexture, index: 2)
                    var uniforms = makeMaterialUniforms(renderSettings: document.renderSettings,
                                                        material: material, settings: settings,
                                                        transparent: transparentPass, flags: 0,
                                                        texturePresent: hasTexture, spherePresent: hasSphere,
                                                        toonPresent: settings.useToon)
                    encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MMDMaterialUniforms>.stride, index: 1)
                    encoder.setCullMode(settings.doubleSided ? .none : .back)
                    encoder.drawIndexedPrimitives(type: .triangle, indexCount: submesh.indexCount,
                                                  indexType: .uint32, indexBuffer: item.mesh.indexBuffer,
                                                  indexBufferOffset: submesh.indexBufferOffset)
                    draws += 1
                    triangles += submesh.indexCount / 3
                }
            }

            if effectiveEdges {
                encoder.setRenderPipelineState(edgePipeline)
                encoder.setDepthStencilState(overlayDepthState)
                encoder.setDepthBias(0.0006, slopeScale: 1.2, clamp: 0)
                // 描边着色器的槽位与主体相反：palette 在 8、SDEF 在 9。
                if let palette = item.paletteBuffer { encoder.setVertexBuffer(palette, offset: 0, index: 8) }
                encoder.setVertexBuffer(item.mesh.sdefBuffer, offset: 0, index: 9)
                setScene(scene, encoder: encoder, vertexIndex: 6)
                var edgeScene = scene
                encoder.setFragmentBytes(&edgeScene, length: MemoryLayout<MMDSceneUniforms>.stride, index: 1)
                encoder.setCullMode(.front)
                for submesh in item.mesh.subMeshes {
                    let materialIndex = submesh.materialIndex
                    guard item.model.materials.indices.contains(materialIndex),
                          item.materialSettings.indices.contains(materialIndex) else { continue }
                    let material = item.model.materials[materialIndex]
                    let settings = item.materialSettings[materialIndex]
                    guard settings.visible, settings.hasEdge, settings.edgeSize > 0,
                          settings.diffuse.w >= 0.999 else { continue }
                    let hasTexture = settings.useTexture && material.textureIndex >= 0
                    let baseTexture = hasTexture
                        ? textures.embeddedOrFallback(index: material.textureIndex, model: item.model,
                                                     baseDirectory: item.baseDirectory, fallbackRoot: item.fallbackRoot)
                        : textures.whiteTexture
                    encoder.setFragmentTexture(baseTexture, index: 0)
                    var uniforms = makeMaterialUniforms(renderSettings: document.renderSettings,
                                                        material: material, settings: settings,
                                                        transparent: false, flags: 0,
                                                        texturePresent: hasTexture, spherePresent: false, toonPresent: false)
                    encoder.setVertexBytes(&uniforms, length: MemoryLayout<MMDMaterialUniforms>.stride, index: 7)
                    encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MMDMaterialUniforms>.stride, index: 0)
                    encoder.drawIndexedPrimitives(type: .triangle, indexCount: submesh.indexCount,
                                                  indexType: .uint32, indexBuffer: item.mesh.indexBuffer,
                                                  indexBufferOffset: submesh.indexBufferOffset)
                    draws += 1
                    triangles += submesh.indexCount / 3
                }
                encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
            }
        }
        return (draws, triangles)
    }

    // MARK: - 画质与性能

    private var autoScale: CGFloat = 1.0
    private var autoLevel = 0

    private var effectiveEdges: Bool {
        guard let document else { return false }
        let settings = document.renderSettings
        guard settings.edgesEnabled, settings.renderMode.usesEdges else { return false }
        if settings.qualityMode == .performance { return false }
        if settings.qualityMode == .auto { return autoLevel < 2 }
        return true
    }

    private var effectiveShadow: Bool {
        guard let document else { return false }
        let settings = document.renderSettings
        guard settings.showGroundShadow else { return false }
        if settings.qualityMode == .performance { return false }
        if settings.qualityMode == .auto { return autoLevel < 2 }
        return true
    }

    private func applyQualityIfNeeded() {
        guard let document else { return }
        let mode = document.renderSettings.qualityMode
        if appliedQuality == mode { return }
        appliedQuality = mode
        switch mode {
        case .auto:
            autoScale = 1.0
            autoLevel = 0
            renderScale = 1.0
            view?.preferredFramesPerSecond = max(60, UIScreen.main.maximumFramesPerSecond)
        case .high:
            renderScale = 1.0
            view?.preferredFramesPerSecond = max(60, UIScreen.main.maximumFramesPerSecond)
        case .balanced:
            renderScale = CGFloat(mode.baseScale)
            view?.preferredFramesPerSecond = 60
        case .performance:
            renderScale = CGFloat(mode.baseScale)
            view?.preferredFramesPerSecond = 60
        }
        onRenderScaleChange?(renderScale)
        lastAdaptiveChange = CACurrentMediaTime()
    }

    private func recordFrame(cpu: Double, gpu: Double, draws: Int, triangles: Int) {
        let now = CACurrentMediaTime()
        var snapshot: (fps: Double, cpu: Double, gpu: Double, draws: Int, tris: Int)?
        statsLock.lock()
        statsFrames += 1
        statsCPUSum += cpu
        statsGPUSum += gpu
        statsDrawSum += draws
        statsTriangleSum += triangles
        let elapsed = now - statsWindowStart
        if elapsed >= 0.5 {
            snapshot = (Double(statsFrames) / max(elapsed, 0.001),
                        statsCPUSum / Double(max(statsFrames, 1)),
                        statsGPUSum / Double(max(statsFrames, 1)),
                        statsDrawSum / max(statsFrames, 1),
                        statsTriangleSum / max(statsFrames, 1))
            statsFrames = 0
            statsCPUSum = 0
            statsGPUSum = 0
            statsDrawSum = 0
            statsTriangleSum = 0
            statsWindowStart = now
        }
        statsLock.unlock()

        guard let snapshot else { return }
        DispatchQueue.main.async { [weak self] in
            self?.applyPerformanceSnapshot(fps: snapshot.fps,
                                           cpu: snapshot.cpu,
                                           gpu: snapshot.gpu,
                                           draws: snapshot.draws,
                                           triangles: snapshot.tris)
        }
    }

    private func applyPerformanceSnapshot(fps: Double, cpu: Double, gpu: Double,
                                          draws: Int, triangles: Int) {
        guard let document else { return }
        var stats = document.renderStats
        stats.fps = fps
        stats.frameMilliseconds = 1000 / max(fps, 0.001)
        stats.cpuMilliseconds = cpu * 1000
        stats.gpuMilliseconds = gpu > 0 ? gpu * 1000 : cpu * 1000
        stats.drawCalls = draws
        stats.triangles = triangles
        stats.renderScale = Double(renderScale)
        stats.resolution = "\(Int((view?.drawableSize.width ?? 0).rounded()))×\(Int((view?.drawableSize.height ?? 0).rounded()))"
        stats.qualityLabel = document.renderSettings.qualityMode.rawValue
            + (document.renderSettings.qualityMode == .auto ? " · \(autoLevel == 0 ? "全质量" : (autoLevel == 1 ? "降采样" : "精简"))" : "")
        stats.missingTextures = textures?.missingCount ?? 0
        document.renderStats = stats
        let names = textures?.missingTextureNames ?? []
        if document.missingTextureNames != names { document.missingTextureNames = names }

        guard document.renderSettings.qualityMode == .auto else { return }
        guard photoRestoreScale == nil else { return }
        let now = CACurrentMediaTime()
        guard now - lastAdaptiveChange > 1.0 else { return }
        let target = Double(max(30, view?.preferredFramesPerSecond ?? 60))
        let budget = 1000 / target
        let frameMs = stats.frameMilliseconds
        let tooSlow = frameMs > budget * 1.18 || (gpu > 0 && gpu > budget * 0.95)
        if tooSlow {
            if renderScale > 0.68 {
                autoScale = max(0.65, renderScale - 0.1)
                renderScale = autoScale
                onRenderScaleChange?(renderScale)
            } else if autoLevel < 2 {
                autoLevel += 1
                if autoLevel == 2 {
                    autoScale = 0.7
                    renderScale = autoScale
                    onRenderScaleChange?(renderScale)
                }
            }
            lastAdaptiveChange = now
        } else if frameMs < budget * 0.72, renderScale < 1.0 {
            autoScale = min(1.0, renderScale + 0.05)
            renderScale = autoScale
            onRenderScaleChange?(renderScale)
            lastAdaptiveChange = now
        }
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        // MTKView 会自动重建渲染目标。
    }

    func draw(in view: MTKView) {
        let cpuStart = CACurrentMediaTime()
        applyQualityIfNeeded()
        reloadIfNeeded()

        if let document {
            view.clearColor = MTLClearColor(red: Double(document.renderSettings.backgroundColor.x),
                                            green: Double(document.renderSettings.backgroundColor.y),
                                            blue: Double(document.renderSettings.backgroundColor.z),
                                            alpha: 1)
        }

        guard let drawable = view.currentDrawable,
              let descriptor = view.currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer() else { return }

        // 永远从清空的附件开始。依赖 MTKView 的默认
        // 描述符，某些设备上会留下上一帧的姿势，
        // 看上去像每一帧都叠在上一帧上。
        descriptor.colorAttachments[0].loadAction = .clear
        if let document {
            descriptor.colorAttachments[0].clearColor = MTLClearColor(
                red: Double(document.renderSettings.backgroundColor.x),
                green: Double(document.renderSettings.backgroundColor.y),
                blue: Double(document.renderSettings.backgroundColor.z),
                alpha: 1)
        }
        if let depth = descriptor.depthAttachment {
            depth.loadAction = .clear
            depth.clearDepth = 1.0
            depth.storeAction = .dontCare
        }

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            commandBuffer.present(drawable)
            commandBuffer.commit()
            return
        }

        var drawCalls = 0
        var triangles = 0

        guard let document, let mesh, let skeleton, let textures else {
            encoder.endEncoding()
            commandBuffer.present(drawable)
            commandBuffer.commit()
            return
        }
        let model = document.model
        // 渲染采样亚帧位置，而 `currentFrame` 仍按 30 Hz
        // 发布；没有这一层，120 Hz 画布会把同一个姿势
        // 连放四遍。
        let renderFrame = document.interpolatedFrame()

        refreshMorphPositions(document: document, model: model, frame: renderFrame)

        if autoOrbitEnabled {
            let now = CACurrentMediaTime()
            if lastAutoOrbitTime > 0 {
                let delta = min(0.05, max(0.0, now - lastAutoOrbitTime))
                camera.yaw += Float(delta) * 0.14
            }
            lastAutoOrbitTime = now
        } else {
            lastAutoOrbitTime = 0
        }

        let aspect = Float(max(1, view.drawableSize.width) / max(1, view.drawableSize.height))
        let bounds = mesh.bounds
        let eye: SIMD3<Float>
        let target: SIMD3<Float>
        let fovDegrees: Float

        if document.useCameraMotion, !document.activeCameraKeys.isEmpty,
           let pose = VMDMotion.evaluateCamera(keys: document.activeCameraKeys, frame: renderFrame) {
            eye = pose.eye
            target = pose.target
            fovDegrees = pose.fovDegrees
        } else {
            eye = camera.eye
            target = camera.target
            fovDegrees = camera.fovDegrees
        }

        let radius = max(bounds.radius, 0.5)
        let near = max(0.02, min(camera.distance * 0.02, radius * 0.2))
        let far = max(radius * 8, camera.distance + radius * 6) + 50
        let viewMatrix = mmdLookAt(eye: eye, center: target, up: SIMD3<Float>(0, 1, 0))
        let projection = mmdPerspective(fovYRadians: mmdRadians(fovDegrees), aspect: aspect, near: near, far: far)

        let animations = document.effectiveBoneAnimations(frame: renderFrame)
        let pose = skeleton.solve(animations: animations, model: model, ikEnabled: document.ikEnabled)
        currentPose = pose

        let lightSettings = document.renderSettings
        let groundY = bounds.minPoint.y
        let gridSpacing = max(0.05, bounds.height / 20)
        var scene = makeSceneUniforms(renderSettings: lightSettings,
                                      viewProjection: canvasAdjustedProjection(projection, document: document) * viewMatrix,
                                      view: viewMatrix,
                                      eye: eye,
                                      groundY: groundY,
                                      gridSpacing: gridSpacing,
                                      viewportWidth: Float(max(1, view.drawableSize.width)),
                                      viewportHeight: Float(max(1, view.drawableSize.height)))

        encoder.setViewport(MTLViewport(originX: 0, originY: 0,
                                        width: Double(view.drawableSize.width),
                                        height: Double(view.drawableSize.height),
                                        znear: 0, zfar: 1))
        encoder.setCullMode(.none)
        encoder.setFrontFacing(mesh.frontWinding)
        encoder.setTriangleFillMode(.fill)

        // 摄影棚背景：全屏渐变 + 柔和的中心光晕。
        // 最先绘制，对着已清空的深度缓冲做深度测试。
        drawBackdrop(encoder: encoder, settings: document.renderSettings,
                     aspect: Float(max(1, view.drawableSize.width) / max(1, view.drawableSize.height)),
                     document: document)
        drawCalls += 1
        encoder.setTriangleFillMode(document.renderSettings.renderMode == .wireframe ? .lines : .fill)

        // 网格
        if document.renderSettings.showGrid, let gridBuffer, gridVertexCount > 0 {
            encoder.setRenderPipelineState(gridPipeline)
            encoder.setDepthStencilState(overlayDepthState)
            encoder.setVertexBuffer(gridBuffer, offset: 0, index: 0)
            setScene(scene, encoder: encoder, vertexIndex: 1)
            var sceneForFragment = scene
            encoder.setFragmentBytes(&sceneForFragment, length: MemoryLayout<MMDSceneUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: gridVertexCount)
            drawCalls += 1
            triangles += gridVertexCount / 3
        }

        // 柔和接触阴影。上一版把每个三角形投到地面上，
        // 填成 55% 黑的平面剪影，
        // 看起来像第二个被压扁的角色。改成径向接触斑，
        // 既让模型落地，又不产生那种伪影。
        if effectiveShadow, let groundShadowBuffer, groundShadowVertexCount > 0 {
            encoder.setRenderPipelineState(contactShadowPipeline)
            encoder.setDepthStencilState(shadowDepthState)
            encoder.setVertexBuffer(groundShadowBuffer, offset: 0, index: 0)
            setScene(scene, encoder: encoder, vertexIndex: 1)
            encoder.setCullMode(.none)
            encoder.setTriangleFillMode(.fill)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0,
                                   vertexCount: groundShadowVertexCount)
            encoder.setTriangleFillMode(document.renderSettings.renderMode == .wireframe ? .lines : .fill)
            drawCalls += 1
        }

        // 主体：与实时绘制同一套分档 —— 普通不透明 → 内衬 → 半透明，
        // 同档内部按 PMX 声明顺序。导出和画布必须一致，否则「画布正常、
        // 保存出来裙内糊一片」。
        bindMeshBuffers(encoder, mesh: mesh)
        setScene(scene, encoder: encoder, vertexIndex: 6)
        if let paletteBuffer = updatePaletteBuffer(pose.palettes) {
            encoder.setVertexBuffer(paletteBuffer, offset: 0, index: 7)
        }
        encoder.setFragmentBytes(&scene, length: MemoryLayout<MMDSceneUniforms>.stride, index: 0)

        let drawOrder = orderedSubMeshes(mesh, model: model, document: document)
        var drawnTranslucent: Bool?
        var drawnLining: Bool?

        for submesh in drawOrder {
            let materialIndex = submesh.materialIndex
            guard document.materialSettings.indices.contains(materialIndex) else { continue }
            let settings = document.materialSettings[materialIndex]
            guard settings.visible, settings.diffuse.w > 0.002 else { continue }

            let translucent = settings.diffuse.w < 0.999
            let lining = !translucent && Self.isLiningMaterial(model.materials[materialIndex])
            if drawnTranslucent != translucent || drawnLining != lining {
                encoder.setRenderPipelineState(translucent ? meshTransparentPipeline : meshOpaquePipeline)
                encoder.setDepthStencilState(translucent ? overlayDepthState
                                                : (lining ? liningDepthState : opaqueDepthState))
                encoder.setDepthBias(lining ? Self.liningDepthBias : 0,
                                     slopeScale: lining ? 1 : 0, clamp: 0)
                drawnTranslucent = translucent
                drawnLining = lining
            }

            let material = model.materials[materialIndex]
            let baseTexture = (settings.useTexture && material.textureIndex >= 0)
                ? textures.embeddedOrFallback(index: material.textureIndex, model: model, baseDirectory: baseDirectory, fallbackRoot: fallbackRoot)
                : textures.whiteTexture
            let sphereTexture = (material.sphereIndex >= 0 && settings.sphereMode != 0)
                ? textures.embeddedOrFallback(index: material.sphereIndex, model: model, baseDirectory: baseDirectory, fallbackRoot: fallbackRoot)
                : textures.whiteTexture
            let toonTexture = textures.toonTexture(for: material, model: model, baseDirectory: baseDirectory, fallbackRoot: fallbackRoot)
            encoder.setFragmentTexture(baseTexture, index: 0)
            encoder.setFragmentTexture(sphereTexture, index: 1)
            encoder.setFragmentTexture(toonTexture, index: 2)

            var materialUniforms = makeMaterialUniforms(document: document, materialIndex: materialIndex,
                                                        transparent: translucent, flags: 0,
                                                        texturePresent: settings.useTexture && material.textureIndex >= 0,
                                                        spherePresent: material.sphereIndex >= 0 && settings.sphereMode != 0,
                                                        toonPresent: settings.useToon)
            encoder.setFragmentBytes(&materialUniforms, length: MemoryLayout<MMDMaterialUniforms>.stride, index: 1)
            encoder.setCullMode(settings.doubleSided ? .none : .back)
            encoder.drawIndexedPrimitives(type: .triangle,
                                          indexCount: submesh.indexCount,
                                          indexType: .uint32,
                                          indexBuffer: mesh.indexBuffer,
                                          indexBufferOffset: submesh.indexBufferOffset)
            drawCalls += 1
            triangles += submesh.indexCount / 3
        }
        encoder.setDepthBias(0, slopeScale: 0, clamp: 0)

        // 描边 pass
        if effectiveEdges {
            encoder.setRenderPipelineState(edgePipeline)
            encoder.setDepthStencilState(overlayDepthState)
            encoder.setDepthBias(0.0006, slopeScale: 1.2, clamp: 0)
            bindMeshBuffers(encoder, mesh: mesh)
            setScene(scene, encoder: encoder, vertexIndex: 6)
            // 描边着色器把 palette 放在 slot 8、SDEF 放在 9，与主体相反。
            // bindMeshBuffers 把 SDEF 放在 8，两个槽都要重指，
            // 否则外壳会把蒙皮元数据当成 4x4 骨骼矩阵读，
            // 直接炸开。
            if let paletteBuffer = updatePaletteBuffer(pose.palettes) {
                encoder.setVertexBuffer(paletteBuffer, offset: 0, index: 8)
            }
            encoder.setVertexBuffer(mesh.sdefBuffer, offset: 0, index: 9)
            var edgeScene = scene
            encoder.setFragmentBytes(&edgeScene, length: MemoryLayout<MMDSceneUniforms>.stride, index: 1)
            encoder.setCullMode(.front)
            for submesh in mesh.subMeshes {
                let materialIndex = submesh.materialIndex
                guard document.materialSettings.indices.contains(materialIndex) else { continue }
                let settings = document.materialSettings[materialIndex]
                let material = model.materials[materialIndex]
                // 半透明与内衬不描边：薄纱描黑边会像一圈脏影子，内衬的边
                // 还会从外裙下面露出来。
                guard settings.visible, settings.hasEdge, settings.edgeSize > 0,
                      settings.diffuse.w >= 0.999,
                      !Self.isLiningMaterial(material) else { continue }
                let hasTexture = settings.useTexture && material.textureIndex >= 0
                let baseTexture = hasTexture
                    ? textures.embeddedOrFallback(index: material.textureIndex, model: model,
                                                  baseDirectory: baseDirectory, fallbackRoot: fallbackRoot)
                    : textures.whiteTexture
                encoder.setFragmentTexture(baseTexture, index: 0)
                let uniforms = makeMaterialUniforms(document: document, materialIndex: materialIndex,
                                                    transparent: false, flags: 0,
                                                    texturePresent: hasTexture, spherePresent: false,
                                                    toonPresent: false)
                var materialUniforms = uniforms
                encoder.setVertexBytes(&materialUniforms, length: MemoryLayout<MMDMaterialUniforms>.stride, index: 7)
                encoder.setFragmentBytes(&materialUniforms, length: MemoryLayout<MMDMaterialUniforms>.stride, index: 0)
                encoder.drawIndexedPrimitives(type: .triangle,
                                              indexCount: submesh.indexCount,
                                              indexType: .uint32,
                                              indexBuffer: mesh.indexBuffer,
                                              indexBufferOffset: submesh.indexBufferOffset)
                drawCalls += 1
                triangles += submesh.indexCount / 3
            }
            encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
        }

        let attachmentStats = encodeAttachments(encoder, scene: scene, document: document,
                                                characterSkeleton: skeleton, characterPose: pose)
        drawCalls += attachmentStats.draws
        triangles += attachmentStats.triangles

        // 骨骼、场景变换与物理调试叠加层
        if document.renderSettings.showBones || document.sceneEditEnabled
            || document.renderSettings.showRigidBodies
            || document.renderSettings.showPhysicsColliders {
            buildBoneOverlay(document: document, model: model, pose: pose,
                             includeGizmo: document.sceneEditEnabled)
            if let overlayBuffer, overlayCapacity > 0 {
                encoder.setRenderPipelineState(overlayPipeline)
                encoder.setDepthStencilState(document.sceneEditEnabled ? gizmoDepthState : overlayDepthState)
                encoder.setVertexBuffer(overlayBuffer, offset: 0, index: 0)
                setScene(scene, encoder: encoder, vertexIndex: 1)
                encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: overlayCapacity)
                drawCalls += 1
            }
        }

        // Metal 在一条命令缓冲上同时只允许一个编码器。
        // 下面可选的图片/视频 blit 必须等渲染 pass 关闭后
        // 再开始；渲染编码器还开着就创建 blit 编码器是非法的，
        // 可能直接把进程干掉。
        encoder.endEncoding()

        var photoBuffer: MTLBuffer?
        var photoWidth = 0
        var photoHeight = 0
        var photoRowBytes = 0
        if photoPending {
            let texture = drawable.texture
            photoWidth = texture.width
            photoHeight = texture.height
            photoRowBytes = ((photoWidth * 4 + 255) / 256) * 256
            if let buffer = device.makeBuffer(length: photoRowBytes * photoHeight,
                                              options: .storageModeShared),
               let blit = commandBuffer.makeBlitCommandEncoder() {
                blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0,
                          sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                          sourceSize: MTLSize(width: photoWidth, height: photoHeight, depth: 1),
                          to: buffer, destinationOffset: 0,
                          destinationBytesPerRow: photoRowBytes,
                          destinationBytesPerImage: photoRowBytes * photoHeight)
                blit.endEncoding()
                photoBuffer = buffer
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.photoCompletion?(nil)
                    self?.photoCompletion = nil
                    self?.restorePhotoScale()
                }
            }
            photoPending = false
        }

        var videoBuffer: MTLBuffer?
        var videoWidth = 0
        var videoHeight = 0
        var videoRowBytes = 0
        var videoHandler: ((Data, Int, Int, Int) -> Void)?
        if let handler = engineCaptureHandler {
            let now = CACurrentMediaTime()
            if now - lastEngineCaptureTime >= engineCaptureInterval {
                lastEngineCaptureTime = now
                let texture = drawable.texture
                videoWidth = texture.width
                videoHeight = texture.height
                videoRowBytes = ((videoWidth * 4 + 255) / 256) * 256
                let length = videoRowBytes * videoHeight
                if let buffer = device.makeBuffer(length: length, options: .storageModeShared),
                   let blit = commandBuffer.makeBlitCommandEncoder() {
                    blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0,
                              sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                              sourceSize: MTLSize(width: videoWidth, height: videoHeight, depth: 1),
                              to: buffer, destinationOffset: 0,
                              destinationBytesPerRow: videoRowBytes,
                              destinationBytesPerImage: length)
                    blit.endEncoding()
                    videoBuffer = buffer
                    videoHandler = handler
                } else {
                    DispatchQueue.main.async {
                        NotificationCenter.default.post(name: .mmdStopEngineCapture, object: nil)
                    }
                }
            }
        }

        lastDrawCalls = drawCalls
        lastTriangles = triangles
        let cpuElapsed = CACurrentMediaTime() - cpuStart
        commandBuffer.addCompletedHandler { [weak self] buffer in
            let gpuElapsed = max(0, buffer.gpuEndTime - buffer.gpuStartTime)
            self?.recordFrame(cpu: cpuElapsed, gpu: gpuElapsed,
                              draws: drawCalls, triangles: triangles)
            guard let self else { return }
            if let photoBuffer {
                let image = Self.image(from: photoBuffer,
                                       width: photoWidth, height: photoHeight,
                                       bytesPerRow: photoRowBytes)
                DispatchQueue.main.async {
                    self.photoCompletion?(image)
                    self.photoCompletion = nil
                    self.restorePhotoScale()
                }
            }
            if let videoBuffer, let videoHandler, videoWidth > 0, videoHeight > 0 {
                let data = Data(bytes: videoBuffer.contents(), count: videoRowBytes * videoHeight)
                DispatchQueue.global(qos: .userInitiated).async {
                    videoHandler(data, videoWidth, videoHeight, videoRowBytes)
                }
            }
        }

        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    // MARK: - 材质分档

    /// 内衬往里推的深度量，单位是归一化深度。
    ///
    /// 约为 2 米处 8 毫米 —— 比裙布厚，比「内衬真的露在外面」的距离小得多。
    /// 配合 `liningDepthState` 的严格小于，和外层重合（或只差几毫米）的内衬
    /// 一律判负。
    static let liningDepthBias: Float = 0.00003

    /// 名字里带「里面那一层」意味的材质：裙内、带内、内衬、裏地……
    ///
    /// 这一类图层常常是外层的一片复制（顶点几乎重合、贴图换成素色衬布），
    /// 作者在 MMD 里靠深度测试让外层把它挡住。名字是唯一可靠的信号：
    /// PMX 的材质标志位里没有「内衬」这个位。
    private static let liningKeywords = [
        "裙内", "裙內", "带内", "帶內", "帯内", "内衬", "內襯", "内裙", "衬裙",
        "内側", "内侧", "内面", "裏地", "里地", "裏", "inner", "lining",
        "underside", "underlay",
    ]

    static func isLiningMaterial(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        let lower = name.lowercased()
        return liningKeywords.contains { lower.contains($0) }
    }

    /// 日文名与英文名都看：有些转换工具只在一侧保留原始命名。
    static func isLiningMaterial(_ material: PMXMaterial) -> Bool {
        isLiningMaterial(material.name) || isLiningMaterial(material.nameEn)
    }

    /// 材质的绘制顺序：普通不透明 → 内衬 → 半透明。
    ///
    /// 每一档内部仍按 PMX 声明顺序，所以「同档里的多层布料谁压谁」还是作者
    /// 写的顺序。跨档重排只影响两类材质：半透明（必须最后画、不写深度）和
    /// 内衬（和外层完全重合时必须输）。
    private func orderedSubMeshes(_ mesh: MMDMesh, model: PMXModel,
                                 document: MMDModelDocument) -> [MMDSubMesh] {
        var solid: [MMDSubMesh] = []
        var lining: [MMDSubMesh] = []
        var blended: [MMDSubMesh] = []
        solid.reserveCapacity(mesh.subMeshes.count)

        for submesh in mesh.subMeshes {
            let index = submesh.materialIndex
            guard index < model.materials.count,
                  document.materialSettings.indices.contains(index) else { continue }
            let settings = document.materialSettings[index]
            if settings.diffuse.w < 0.999 {
                blended.append(submesh)
            } else if Self.isLiningMaterial(model.materials[index]) {
                lining.append(submesh)
            } else {
                solid.append(submesh)
            }
        }
        return solid + lining + blended
    }

    // MARK: - 辅助

    private static func image(from buffer: MTLBuffer, width: Int, height: Int,
                              bytesPerRow: Int) -> UIImage? {
        guard width > 0, height > 0, bytesPerRow >= width * 4 else { return nil }
        let length = bytesPerRow * height
        guard length > 0, buffer.length >= length else { return nil }
        let data = Data(bytes: buffer.contents(), count: length)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let cgImage = CGImage(width: width, height: height,
                                    bitsPerComponent: 8, bitsPerPixel: 32,
                                    bytesPerRow: bytesPerRow, space: colorSpace,
                                    bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                                    provider: provider, decode: nil,
                                    shouldInterpolate: true, intent: .defaultIntent) else {
            return nil
        }
        return UIImage(cgImage: cgImage, scale: UIScreen.main.scale, orientation: .up)
    }

    private func makeBackdrop(document: MMDModelDocument) -> MMDStudioBackdropUniforms {
        let settings = document.renderSettings
        let profile = settings.style.profile
        let tuning = settings.tuning
        let top: SIMD4<Float>
        let bottom: SIMD4<Float>
        let glow: SIMD4<Float>
        if tuning.followStyleBackdrop {
            // 每套画风自带摄影棚：原神是通透的天光、星穹是深空蓝、
            // 绝区零是暗底霓虹、写实是中性灰棚。
            top = profile.backdropTop
            bottom = profile.backdropBottom
            glow = profile.backdropGlow
        } else {
            let background = settings.backgroundColor
            top = SIMD4<Float>(min(1, background.x * 1.25 + 0.035),
                               min(1, background.y * 1.22 + 0.040),
                               min(1, background.z * 1.18 + 0.050), 1)
            bottom = SIMD4<Float>(background.x * 0.42, background.y * 0.40,
                                  background.z * 0.44, 1)
            glow = profile.backdropGlow
        }
        return MMDStudioBackdropUniforms(topColor: top,
                                         bottomColor: bottom,
                                         glowColor: glow,
                                         params: SIMD4<Float>(clamp(tuning.backdropGlow, 0.0, 1.0),
                                                              clamp(tuning.backdropVignette, 0.0, 1.0),
                                                              0, 0))
    }

    private func rebuildGroundOverlays(bounds: MMDBox) {
        rebuildGrid(bounds: bounds)
        rebuildContactShadow(bounds: bounds)
    }

    private func rebuildContactShadow(bounds: MMDBox) {
        let groundY = bounds.minPoint.y + 0.004
        let radius = max(bounds.radius * 1.08, 3)
        let center = SIMD3<Float>(bounds.center.x, groundY, bounds.center.z)
        let corners: [(SIMD3<Float>, SIMD2<Float>)] = [
            (SIMD3<Float>(center.x - radius, groundY, center.z - radius), SIMD2<Float>(0, 0)),
            (SIMD3<Float>(center.x + radius, groundY, center.z - radius), SIMD2<Float>(1, 0)),
            (SIMD3<Float>(center.x + radius, groundY, center.z + radius), SIMD2<Float>(1, 1)),
            (SIMD3<Float>(center.x - radius, groundY, center.z - radius), SIMD2<Float>(0, 0)),
            (SIMD3<Float>(center.x + radius, groundY, center.z + radius), SIMD2<Float>(1, 1)),
            (SIMD3<Float>(center.x - radius, groundY, center.z + radius), SIMD2<Float>(0, 1))
        ]
        let vertices = corners.map { pair in
            MMDDrawVertex(position: pair.0, color: SIMD4<Float>(pair.1.x, pair.1.y, 0, 1))
        }
        groundShadowVertexCount = vertices.count
        groundShadowBuffer = device.makeBuffer(bytes: vertices,
                                               length: MemoryLayout<MMDDrawVertex>.stride * vertices.count,
                                               options: .storageModeShared)
    }

    private func rebuildGrid(bounds: MMDBox) {
        let groundY = bounds.minPoint.y
        let extent = max(bounds.radius * 40, 60)
        let corners: [SIMD3<Float>] = [
            SIMD3<Float>(-extent, groundY, -extent),
            SIMD3<Float>(extent, groundY, -extent),
            SIMD3<Float>(extent, groundY, extent),
            SIMD3<Float>(-extent, groundY, -extent),
            SIMD3<Float>(extent, groundY, extent),
            SIMD3<Float>(-extent, groundY, extent)
        ]
        let vertices = corners.map { MMDDrawVertex(position: $0, color: SIMD4<Float>(1, 1, 1, 1)) }
        gridVertexCount = vertices.count
        gridBuffer = device.makeBuffer(bytes: vertices,
                                       length: MemoryLayout<MMDDrawVertex>.stride * vertices.count,
                                       options: .storageModeShared)
    }

    private func ensureOverlayCapacity(_ count: Int) -> MTLBuffer? {
        if let overlayBuffer, overlayAllocated >= count { return overlayBuffer }
        let capacity = max(count, 256)
        overlayAllocated = capacity
        let buffer = device.makeBuffer(length: MemoryLayout<MMDDrawVertex>.stride * capacity,
                                       options: .storageModeShared)
        overlayBuffer = buffer
        overlayCapacity = capacity
        return buffer
    }

    private func updatePaletteBuffer(_ palettes: [simd_float4x4]) -> MTLBuffer? {
        guard !palettes.isEmpty else { return nil }
        if paletteBuffer == nil || paletteCapacity < palettes.count {
            paletteCapacity = palettes.count
            paletteBuffer = device.makeBuffer(length: MemoryLayout<simd_float4x4>.stride * palettes.count,
                                              options: .storageModeShared)
        }
        guard let paletteBuffer else { return nil }
        let pointer = paletteBuffer.contents().bindMemory(to: simd_float4x4.self, capacity: palettes.count)
        for index in palettes.indices { pointer[index] = palettes[index] }
        return paletteBuffer
    }

    private func buildBoneOverlay(document: MMDModelDocument, model: PMXModel, pose: MMDSkeletonPose,
                                  includeGizmo: Bool = false) {
        var vertices = [MMDDrawVertex]()
        var reserved = model.bones.count * 2 + 160
        if document.renderSettings.showRigidBodies {
            reserved += model.rigidBodies.count * 120
        }
        if document.renderSettings.showPhysicsColliders {
            reserved += document.physicsColliderDebug.count * 64
        }
        vertices.reserveCapacity(reserved)

        let normalColor = SIMD4<Float>(0.25, 0.85, 1.0, 0.62)
        let selectedColor = SIMD4<Float>(1.0, 0.62, 0.18, 1.0)
        let highlightColor = SIMD4<Float>(1.0, 0.85, 0.3, 0.9)

        if document.renderSettings.showBones,
           !model.bones.isEmpty, pose.worldMatrices.count == model.bones.count {
            for (index, bone) in model.bones.enumerated() {
                let position = pose.worldMatrices[index].translation
                if bone.parentIndex >= 0 && bone.parentIndex < model.bones.count {
                    let parent = pose.worldMatrices[bone.parentIndex].translation
                    let color = index == document.selectedBoneIndex ? selectedColor : normalColor
                    vertices.append(MMDDrawVertex(position: position, color: color))
                    vertices.append(MMDDrawVertex(position: parent, color: color))
                }
                if bone.tailIndex >= 0 && bone.tailIndex < model.bones.count {
                    let tail = pose.worldMatrices[bone.tailIndex].translation
                    vertices.append(MMDDrawVertex(position: position, color: normalColor))
                    vertices.append(MMDDrawVertex(position: tail, color: normalColor))
                }
            }

            if document.selectedBoneIndex >= 0 && document.selectedBoneIndex < model.bones.count {
                let center = pose.worldMatrices[document.selectedBoneIndex].translation
                let size = max(model.bounds.height * 0.015, 0.02)
                let axes: [SIMD3<Float>] = [SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 1, 0), SIMD3<Float>(0, 0, 1)]
                for axis in axes {
                    vertices.append(MMDDrawVertex(position: center - axis * size, color: selectedColor))
                    vertices.append(MMDDrawVertex(position: center + axis * size, color: selectedColor))
                }
                if let ik = model.bones[document.selectedBoneIndex].ik,
                   ik.targetIndex >= 0 && ik.targetIndex < model.bones.count {
                    let target = pose.worldMatrices[ik.targetIndex].translation
                    vertices.append(MMDDrawVertex(position: center, color: highlightColor))
                    vertices.append(MMDDrawVertex(position: target, color: highlightColor))
                }
            }
        }

        if includeGizmo, let center = editorSelectionCenter(document: document, pose: pose) {
            let size = max(model.bounds.height * 0.13, 0.25)
            let axes: [SIMD3<Float>] = [SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 1, 0), SIMD3<Float>(0, 0, 1)]
            let colors = [SIMD4<Float>(1, 0.18, 0.18, 1), SIMD4<Float>(0.45, 1, 0.25, 1), SIMD4<Float>(0.18, 0.55, 1, 1)]
            for axisIndex in 0..<3 {
                let axis = axes[axisIndex]
                let end = center + axis * size
                let color = colors[axisIndex]
                if document.transformMode == .rotate {
                    let otherA = axes[(axisIndex + 1) % 3]
                    let otherB = axes[(axisIndex + 2) % 3]
                    let segments = 28
                    for segment in 0..<segments {
                        let a = Float(segment) / Float(segments) * 2 * Float.pi
                        let b = Float(segment + 1) / Float(segments) * 2 * Float.pi
                        let ca = cosf(a) * size
                        let sa = sinf(a) * size
                        let cb = cosf(b) * size
                        let sb = sinf(b) * size
                        let p0 = center + otherA * ca + otherB * sa
                        let p1 = center + otherA * cb + otherB * sb
                        vertices.append(MMDDrawVertex(position: p0, color: color))
                        vertices.append(MMDDrawVertex(position: p1, color: color))
                    }
                } else {
                    vertices.append(MMDDrawVertex(position: center, color: color))
                    vertices.append(MMDDrawVertex(position: end, color: color))
                    let other = axes[(axisIndex + 1) % 3]
                    let headSize = size * 0.12
                    vertices.append(MMDDrawVertex(position: end, color: color))
                    vertices.append(MMDDrawVertex(position: end - axis * headSize + other * headSize * 0.55, color: color))
                    vertices.append(MMDDrawVertex(position: end, color: color))
                    vertices.append(MMDDrawVertex(position: end - axis * headSize - other * headSize * 0.55, color: color))
                    if document.transformMode == .scale {
                        let thirdAxis = axes[(axisIndex + 2) % 3]
                        let offsetA = other * (size * 0.055)
                        let offsetB = thirdAxis * (size * 0.055)
                        let c0 = end - offsetA - offsetB
                        let c1 = end + offsetA - offsetB
                        let c2 = end + offsetA + offsetB
                        let c3 = end - offsetA + offsetB
                        let corners = [c0, c1, c2, c3]
                        for corner in 0..<4 {
                            vertices.append(MMDDrawVertex(position: corners[corner], color: color))
                            vertices.append(MMDDrawVertex(position: corners[(corner + 1) % 4], color: color))
                        }
                    }
                }
            }
        }

        if document.renderSettings.showRigidBodies || document.renderSettings.showPhysicsColliders {
            appendPhysicsWireframe(document: document, model: model, pose: pose, into: &vertices)
        }

        guard !vertices.isEmpty, let buffer = ensureOverlayCapacity(vertices.count) else {
            overlayCapacity = 0
            return
        }
        let raw = buffer.contents().bindMemory(to: MMDDrawVertex.self, capacity: vertices.count)
        for index in vertices.indices { raw[index] = vertices[index] }
        overlayCapacity = vertices.count
    }

    /// 物理阶段的线框。这里故意画两种东西：
    /// PMX 文件声明的刚体，以及布料求解器真正
    /// 参与测试的碰撞球（从网格实测）。
    /// 在转换过的角色上这两者会对不上，
    /// 而那个偏差正是「大腿明明有碰撞体、
    /// 裙子还是切过去」的样子。
    /// 底部面板占位时，把画面整体上移并缩小，模型仍完整落在可见区域。
    /// 平移量以 NDC 计（-1…1），0.34 约等于屏幕高度的 17%。
    private func canvasAdjustedProjection(_ projection: simd_float4x4,
                                          document: MMDModelDocument) -> simd_float4x4 {
        let target = max(0, min(0.6, document.canvasLift))
        smoothedCanvasLift += (target - smoothedCanvasLift) * 0.18
        if abs(target - smoothedCanvasLift) < 0.002 { smoothedCanvasLift = target }
        guard smoothedCanvasLift > 0.001 else { return projection }
        let zoom = 1 - smoothedCanvasLift * 0.42
        var adjust = matrix_identity_float4x4
        adjust.columns.0.x = 1 / zoom
        adjust.columns.1.y = 1 / zoom
        adjust.columns.3.y = smoothedCanvasLift
        return adjust * projection
    }

    private func appendPhysicsWireframe(document: MMDModelDocument, model: PMXModel,
                                        pose: MMDSkeletonPose,
                                        into vertices: inout [MMDDrawVertex]) {
        let dynamicColor = SIMD4<Float>(1.0, 0.52, 0.15, 0.95)
        let kinematicColor = SIMD4<Float>(0.35, 0.85, 0.98, 0.85)
        // 静止刚体只是背景参照；让它们保持高亮，
        // 250 个刚体就成了一道挡住模型的墙。
        let staticColor = SIMD4<Float>(0.58, 0.63, 0.72, 0.30)
        let colliderColor = SIMD4<Float>(0.32, 1.0, 0.55, 0.5)
        let hasMatrix = pose.worldMatrices.count == model.bones.count
        let restWorld = skeleton?.restWorld ?? []

        if document.renderSettings.showRigidBodies {
            let segments = model.rigidBodies.count > 140 ? 8 : 16
            for body in model.rigidBodies {
                let boneMatrix: simd_float4x4
                if body.boneIndex >= 0, hasMatrix,
                   pose.worldMatrices.indices.contains(body.boneIndex) {
                    boneMatrix = pose.worldMatrices[body.boneIndex]
                } else {
                    boneMatrix = matrix_identity_float4x4
                }
                // PMX 刚体的 position / rotation 存的是**模型坐标系下的绝对值**，
                // 不是骨骼局部偏移。要让它跟着骨骼动，必须取「骨骼当前矩阵 ×
                // 绑定矩阵的逆」这个差量去搬，直接乘骨骼矩阵会把绝对坐标又变换一遍，
                // 于是每个盒子都被甩到两倍远处，看起来就是「框架比模型大一圈」。
                let boneMotion: simd_float4x4
                if body.boneIndex >= 0, restWorld.indices.contains(body.boneIndex) {
                    boneMotion = boneMatrix * restWorld[body.boneIndex].inverse
                } else {
                    boneMotion = matrix_identity_float4x4
                }
                // rotation 在 PMX 里已经是弧度，再乘 π/180 会让所有盒子近乎轴对齐。
                let rotation = quatFromEuler(body.rotation)
                let world = boneMotion
                    * simd_float4x4.translation(body.position)
                    * simd_float4x4(quaternion: rotation)
                let center = world.translation
                let axisX = SIMD3<Float>(world.columns.0.x, world.columns.0.y, world.columns.0.z).unit
                let axisY = SIMD3<Float>(world.columns.1.x, world.columns.1.y, world.columns.1.z).unit
                let axisZ = SIMD3<Float>(world.columns.2.x, world.columns.2.y, world.columns.2.z).unit

                let color: SIMD4<Float>
                switch body.mode {
                case 2: color = dynamicColor
                case 1: color = kinematicColor
                default: color = staticColor
                }

                switch body.shape {
                case 1:
                    appendBoxWireframe(center: center, axisX: axisX, axisY: axisY, axisZ: axisZ,
                                       half: body.size, color: color, into: &vertices)
                case 2:
                    appendCapsuleWireframe(center: center, axisX: axisX, axisY: axisY, axisZ: axisZ,
                                           radius: abs(body.size.x), height: abs(body.size.y),
                                           segments: segments, color: color, into: &vertices)
                default:
                    appendSphereWireframe(center: center, axisX: axisX, axisY: axisY, axisZ: axisZ,
                                          radius: abs(body.size.x), segments: segments,
                                          color: color, into: &vertices)
                }
            }
        }

        if document.renderSettings.showPhysicsColliders {
            for collider in document.physicsColliderDebug {
                guard collider.bone >= 0, hasMatrix,
                      pose.worldMatrices.indices.contains(collider.bone) else { continue }
                let matrix = pose.worldMatrices[collider.bone]
                let rotated = matrix * SIMD4<Float>(collider.offset, 0)
                let center = matrix.translation + SIMD3<Float>(rotated.x, rotated.y, rotated.z)
                let axisX = SIMD3<Float>(1, 0, 0)
                let axisY = SIMD3<Float>(0, 1, 0)
                let axisZ = SIMD3<Float>(0, 0, 1)
                appendSphereWireframe(center: center, axisX: axisX, axisY: axisY, axisZ: axisZ,
                                      radius: collider.radius, segments: 10,
                                      color: colliderColor, into: &vertices)
            }
        }
    }

    private func appendSphereWireframe(center: SIMD3<Float>,
                                       axisX: SIMD3<Float>, axisY: SIMD3<Float>, axisZ: SIMD3<Float>,
                                       radius: Float, segments: Int,
                                       color: SIMD4<Float>, into vertices: inout [MMDDrawVertex]) {
        guard radius > 1e-5 else { return }
        appendCircle(center: center, u: axisX, v: axisY, radius: radius,
                     segments: segments, color: color, into: &vertices)
        appendCircle(center: center, u: axisY, v: axisZ, radius: radius,
                     segments: segments, color: color, into: &vertices)
        appendCircle(center: center, u: axisZ, v: axisX, radius: radius,
                     segments: segments, color: color, into: &vertices)
    }

    private func appendCircle(center: SIMD3<Float>, u: SIMD3<Float>, v: SIMD3<Float>,
                              radius: Float, segments: Int,
                              color: SIMD4<Float>, into vertices: inout [MMDDrawVertex]) {
        let count = max(6, segments)
        var previous = center + u * radius
        for index in 1...count {
            let angle = Float(index) / Float(count) * 2 * Float.pi
            let point = center + u * (cosf(angle) * radius) + v * (sinf(angle) * radius)
            vertices.append(MMDDrawVertex(position: previous, color: color))
            vertices.append(MMDDrawVertex(position: point, color: color))
            previous = point
        }
    }

    private func appendBoxWireframe(center: SIMD3<Float>, axisX: SIMD3<Float>, axisY: SIMD3<Float>,
                                    axisZ: SIMD3<Float>, half: SIMD3<Float>,
                                    color: SIMD4<Float>, into vertices: inout [MMDDrawVertex]) {
        let sx = abs(half.x), sy = abs(half.y), sz = abs(half.z)
        guard sx > 1e-5, sy > 1e-5, sz > 1e-5 else { return }
        var corners = [SIMD3<Float>]()
        corners.reserveCapacity(8)
        for z in [-1, 1] {
            for y in [-1, 1] {
                for x in [-1, 1] {
                    corners.append(center + axisX * (Float(x) * sx)
                                   + axisY * (Float(y) * sy) + axisZ * (Float(z) * sz))
                }
            }
        }
        // 角点索引 = (z + 1) * 4 + (y + 1) * 2 + (x + 1)
        let edges: [(Int, Int)] = [
            (0, 1), (2, 3), (4, 5), (6, 7),
            (0, 2), (1, 3), (4, 6), (5, 7),
            (0, 4), (1, 5), (2, 6), (3, 7),
        ]
        for (a, b) in edges {
            vertices.append(MMDDrawVertex(position: corners[a], color: color))
            vertices.append(MMDDrawVertex(position: corners[b], color: color))
        }
    }

    private func appendCapsuleWireframe(center: SIMD3<Float>, axisX: SIMD3<Float>,
                                        axisY: SIMD3<Float>, axisZ: SIMD3<Float>,
                                        radius: Float, height: Float, segments: Int,
                                        color: SIMD4<Float>, into vertices: inout [MMDDrawVertex]) {
        guard radius > 1e-5 else { return }
        let halfHeight = max(0, abs(height)) * 0.5
        let top = center + axisY * halfHeight
        let bottom = center - axisY * halfHeight
        appendCircle(center: top, u: axisX, v: axisZ, radius: radius,
                     segments: segments, color: color, into: &vertices)
        appendCircle(center: bottom, u: axisX, v: axisZ, radius: radius,
                     segments: segments, color: color, into: &vertices)
        for axis in [axisX, -axisX, axisZ, -axisZ] {
            vertices.append(MMDDrawVertex(position: top + axis * radius, color: color))
            vertices.append(MMDDrawVertex(position: bottom + axis * radius, color: color))
        }
    }

    private func editorSelectionCenter(document: MMDModelDocument, pose: MMDSkeletonPose) -> SIMD3<Float>? {
        if let id = document.selectedAttachmentID,
           let attachment = document.attachments.first(where: { $0.id == id }) {
            var matrix = attachment.transformMatrix
            if let bone = attachment.boundBoneIndex,
               let skeleton, skeleton.restWorld.indices.contains(bone), pose.worldMatrices.indices.contains(bone) {
                matrix = pose.worldMatrices[bone] * simd_inverse(skeleton.restWorld[bone]) * matrix
            }
            return matrix.translation
        }
        if let id = document.selectedLightID,
           let light = document.renderSettings.lights.first(where: { $0.id == id }) {
            if light.kind == .sun {
                let direction = simd_length(light.direction) > 0.001 ? simd_normalize(light.direction) : SIMD3<Float>(0, 1, 0)
                return camera.target + direction * max(document.model.bounds.height * 0.55, 2)
            }
            return light.position
        }
        if document.model.bones.indices.contains(document.selectedBoneIndex),
           pose.worldMatrices.indices.contains(document.selectedBoneIndex) {
            return pose.worldMatrices[document.selectedBoneIndex].translation
        }
        return nil
    }
}
