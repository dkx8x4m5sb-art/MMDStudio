//
//  MMDSmokeHarness.swift
//  MMD Studio
//
//  模拟器冒烟测试入口：只在 Debug 构建中生效。
//  通过启动参数传入模型、动作与画风，自动导入并打开画布，
//  把渲染统计写到报告文件，便于 CI 用 simctl 截图核对。
//

#if DEBUG
import SwiftUI

/// 从启动参数里解析出来的测试请求。
struct MMDSmokeRequest {
    let modelPath: String
    let motionPath: String?
    let styleIndex: Int?
    let frame: Float?
    let reportPath: String?
    let holdSeconds: Double

    /// 只有带上 `-MMDSmokeModel <路径>` 才启用测试宿主，
    /// 正常启动完全不受影响。
    static var current: MMDSmokeRequest? {
        let arguments = ProcessInfo.processInfo.arguments
        func value(after key: String) -> String? {
            guard let index = arguments.firstIndex(of: key), index + 1 < arguments.count else {
                return nil
            }
            return arguments[index + 1]
        }
        guard let modelPath = value(after: "-MMDSmokeModel") else { return nil }
        return MMDSmokeRequest(
            modelPath: modelPath,
            motionPath: value(after: "-MMDSmokeMotion"),
            styleIndex: value(after: "-MMDSmokeStyle").flatMap { Int($0) },
            frame: value(after: "-MMDSmokeFrame").flatMap { Float($0) },
            reportPath: value(after: "-MMDSmokeReport"),
            holdSeconds: value(after: "-MMDSmokeHold").flatMap { Double($0) } ?? 9
        )
    }
}

/// 测试宿主：跳过模型库，直接打开画布并等待渲染稳定。
struct MMDSmokeHostView: View {
    let request: MMDSmokeRequest
    @EnvironmentObject private var store: MMDStore
    @State private var document: MMDModelDocument?
    @State private var status = "准备中"
    @State private var failure: String?

    var body: some View {
        Group {
            if let document {
                ModelViewerView(document: document, title: "模拟器测试")
            } else if let failure {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(.orange)
                    Text("测试启动失败")
                        .font(.system(size: 16, weight: .semibold))
                    Text(failure)
                        .font(.system(size: 12))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(status)
                        .font(.system(size: 13))
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .task { await run() }
    }

    @MainActor
    private func run() async {
        var lines: [String] = []
        func record(_ text: String) {
            lines.append(text)
            MMDLog.shared.info("[Smoke] \(text)", category: "Smoke")
        }
        func flush() {
            let reportURL = request.reportPath.map { URL(fileURLWithPath: $0) }
                ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("smoke-report.txt")
            let text = lines.joined(separator: "\n") + "\n"
            try? text.write(to: reportURL, atomically: true, encoding: .utf8)
        }

        do {
            record("version=\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"))")
            record("modelPath=\(request.modelPath)")

            status = "导入模型"
            let entry = try store.importModel(from: URL(fileURLWithPath: request.modelPath))
            record("imported=\(entry.displayName) pmx=\(entry.pmxPath)")

            status = "解析模型"
            let document = try store.open(entry)
            record("parsed vertices=\(document.model.vertices.count) materials=\(document.model.materials.count) bones=\(document.model.bones.count) morphs=\(document.model.morphs.count) textures=\(document.model.textures.count)")

            if let styleIndex = request.styleIndex,
               let style = MMDRenderStyle.allCases.first(where: { Int($0.index) == styleIndex }) {
                document.renderSettings.applyStyleDefaults(style)
                record("style=\(style.rawValue) index=\(Int(style.index)) mode=\(document.renderSettings.renderMode.rawValue)")
            } else {
                record("style=\(document.renderSettings.style.rawValue) (默认)")
            }

            if let motionPath = request.motionPath {
                status = "导入动作"
                let library = MMDMotionLibrary.shared
                let report = try library.importSource(url: URL(fileURLWithPath: motionPath))
                record("motionImport added=\(report.addedMotions) cameras=\(report.addedCameras) skipped=\(report.skipped) failed=\(report.failed.count)")
                let fileName = URL(fileURLWithPath: motionPath).lastPathComponent
                if let asset = library.motions.first(where: { $0.fileName == fileName })
                    ?? library.motions.last {
                    let mapped = try document.loadMotion(asset: asset, from: library)
                    record("motion=\(asset.fileName) frames=\(asset.frameCount) fps=\(asset.frameRate) boneTracks=\(asset.boneTrackCount) morphTracks=\(asset.morphTrackCount) mappedBones=\(mapped)")
                } else {
                    record("motion 未入库")
                }
            }

            document.loopPlayback = true
            self.document = document
            if let frame = request.frame {
                document.seek(to: frame)
            }
            if document.hasMotion {
                document.play()
            }

            // 等待渲染与物理稳定，再收集统计数据。
            let nanoseconds = UInt64(max(1.0, request.holdSeconds) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)

            // 模拟器首次启动时编译管线偶尔会卡住主线程，统计先读到 0；
            // 再多等几个采样，拿到真正稳定的帧率。
            var stats = document.renderStats
            var retries = 0
            while stats.fps <= 0.1 && retries < 8 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                stats = document.renderStats
                retries += 1
            }
            record("stats fps=\(String(format: "%.1f", stats.fps)) ms=\(String(format: "%.1f", stats.frameMilliseconds)) cpu=\(String(format: "%.1f", stats.cpuMilliseconds)) gpu=\(String(format: "%.1f", stats.gpuMilliseconds)) triangles=\(stats.triangles) draws=\(stats.drawCalls) missingTextures=\(stats.missingTextures) resolution=\(stats.resolution)")
            record("state frame=\(String(format: "%.1f", document.currentFrame)) duration=\(String(format: "%.1f", document.duration)) playing=\(document.isPlaying) hasMotion=\(document.hasMotion) visibleMaterials=\(document.materialSettings.filter(\.visible).count)/\(document.materialSettings.count)")
            let bounds = document.model.bounds
            let size = bounds.size
            record("bounds min=(\(String(format: "%.2f", bounds.minPoint.x)),\(String(format: "%.2f", bounds.minPoint.y)),\(String(format: "%.2f", bounds.minPoint.z))) size=\(String(format: "%.2f", size.x))x\(String(format: "%.2f", size.y))x\(String(format: "%.2f", size.z))")
            record("report=ok")
            flush()
        } catch {
            failure = error.localizedDescription
            record("error=\(error.localizedDescription)")
            flush()
        }
    }
}
#endif
