//
//  DEMRelief3DScene.swift
//  ZhishengWeather / Terrain
//
//  Phase 3 引擎 C：SwiftUI ↔ MTKView 封装。
//  首帧使用确定性 fallbackGrid 立即渲染；后台异步拉取真实 9×9 DEM 高程网格后热更新 GPU 缓冲。
//

import MetalKit
import SwiftUI
import UIKit

/// 监听 window 可见性以配合省电闸门暂停渲染。
final class DEMReliefMTKView: MTKView {
    var onWindowVisibilityChange: ((Bool) -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowVisibilityChange?(window != nil)
    }
}

struct DEMRelief3DScene: UIViewRepresentable, TerrainSceneRendering {
    static let mode = TerrainEngineMode.c

    let site: TerrainSite
    let state: AtmosphereVisualState
    let style: TerrainMapStyle

    @Environment(\.scenePhase) private var scenePhase

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> DEMReliefMTKView {
        let mtkView = DEMReliefMTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.depthStencilPixelFormat = .depth32Float
        mtkView.preferredFramesPerSecond = 30
        mtkView.isOpaque = false
        mtkView.backgroundColor = .clear
        mtkView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        mtkView.isMultipleTouchEnabled = false
        mtkView.isUserInteractionEnabled = false

        if let device = mtkView.device {
            let renderer = DEMReliefMetalRenderer(device: device,
                                                  site: site,
                                                  state: state,
                                                  style: style)
            mtkView.delegate = renderer
            context.coordinator.renderer = renderer
        }

        context.coordinator.attach(view: mtkView)
        context.coordinator.setSceneActive(scenePhase == .active)
        mtkView.onWindowVisibilityChange = { [weak coordinator = context.coordinator] visible in
            coordinator?.setWindowVisible(visible)
        }
        context.coordinator.loadDEMIfNeeded(for: site)
        return mtkView
    }

    func updateUIView(_ uiView: DEMReliefMTKView, context: Context) {
        context.coordinator.renderer?.update(site: site, state: state, style: style)
        context.coordinator.setSceneActive(scenePhase == .active)
        context.coordinator.loadDEMIfNeeded(for: site)
    }

    static func dismantleUIView(_ uiView: DEMReliefMTKView, coordinator: Coordinator) {
        coordinator.teardown()
        uiView.onWindowVisibilityChange = nil
        uiView.delegate = nil
        uiView.isPaused = true
    }

    @MainActor
    final class Coordinator: NSObject {
        weak var view: DEMReliefMTKView?
        var renderer: DEMReliefMetalRenderer?

        private var sceneIsActive = true
        private var appIsActive = true
        private var windowIsVisible = false
        private var observers: [NSObjectProtocol] = []
        private var loadedSite: TerrainSite?
        private var fetchTask: Task<Void, Never>?

        func attach(view: DEMReliefMTKView) {
            self.view = view
            windowIsVisible = view.window != nil
            let center = NotificationCenter.default
            observers.append(center.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.appIsActive = false
                    self?.applyGate()
                }
            })
            observers.append(center.addObserver(
                forName: UIApplication.willEnterForegroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.appIsActive = true
                    self?.applyGate()
                }
            })
            applyGate()
        }

        func setSceneActive(_ active: Bool) {
            sceneIsActive = active
            applyGate()
        }

        func setWindowVisible(_ visible: Bool) {
            windowIsVisible = visible
            applyGate()
        }

        func applyGate() {
            let shouldRender = AtmosphereRenderGate.shouldRender(
                isVisible: windowIsVisible,
                sceneIsActive: sceneIsActive,
                appIsActive: appIsActive
            )
            view?.isPaused = !shouldRender
            renderer?.isActive = shouldRender
        }

        func loadDEMIfNeeded(for site: TerrainSite) {
            if let previous = loadedSite, !Self.significantlyDifferent(previous, site) {
                return
            }
            loadedSite = site

            // 站点变更时立即刷新 fallback 网格，避免旧山体残留。
            let fallback = ElevationGridService.fallbackGrid(
                latitude: site.latitude,
                longitude: site.longitude,
                elevation: site.elevation,
                relief: site.relief,
                bearing: site.bearing
            )
            renderer?.updateMesh(DEMTerrainMeshBuilder.buildMesh(from: fallback, resolution: 65))

            fetchTask?.cancel()
            fetchTask = Task { [weak self] in
                guard !Task.isCancelled else { return }
                do {
                    let grid = try await ElevationGridService.shared.fetch(
                        latitude: site.latitude,
                        longitude: site.longitude,
                        spanKilometers: ElevationGridService.defaultSpanKilometers,
                        now: Date()
                    )
                    guard !Task.isCancelled else { return }
                    let mesh = DEMTerrainMeshBuilder.buildMesh(from: grid, resolution: 65)
                    await MainActor.run { [weak self] in
                        self?.renderer?.updateMesh(mesh)
                    }
                } catch {
                    // 网络失败/超时静默保留 fallback 浮雕网格。
                }
            }
        }

        private static func significantlyDifferent(_ lhs: TerrainSite, _ rhs: TerrainSite) -> Bool {
            Swift.abs(lhs.latitude - rhs.latitude) > 0.001
                || Swift.abs(lhs.longitude - rhs.longitude) > 0.001
                || Swift.abs(lhs.relief - rhs.relief) > 1.0
                || Swift.abs(lhs.elevation - rhs.elevation) > 1.0
                || Swift.abs(lhs.bearing - rhs.bearing) > 1.0
        }

        func teardown() {
            fetchTask?.cancel()
            fetchTask = nil
            let center = NotificationCenter.default
            for observer in observers {
                center.removeObserver(observer)
            }
            observers.removeAll()
            renderer?.isActive = false
        }
    }
}
