//
//  AtmosphereRendererView.swift
//  ZhishengWeather（主 App target）
//
//  SwiftUI ↔ MTKView 封装：状态驱动、可见性与前后台门闩自动暂停以省电。
//

import MetalKit
import SwiftUI
import UIKit

/// 缓慢移动的云层与星空可用较低频率。降水、雷暴和交互优先响应。
enum SceneCadence {
    static func fps(limited: Bool, active: Bool) -> Int {
        if active { return limited ? 20 : 30 }
        return limited ? 10 : 15
    }
    static func needsMotion(_ state: AtmosphereVisualState) -> Bool {
        state.thunderstorm || state.rainIntensity > 0.01 || state.snowIntensity > 0.01
    }
}

/// Pro 屏幕无需按原生 3x 分辨率做全屏噪声采样。
class WeatherRenderSurface: MTKView {
    private var pixelLimit: CGFloat = 800
    private var limited = false
    var homeSurface = false
    private var dynamicWeather = true
    private var lastMovement: TimeInterval = 0
    private var previousSun: Double?
    private var previousCamera: SIMD4<Double>?
    private var relaxTask: Task<Void, Never>?

    func track(_ state: AtmosphereVisualState) {
        let camera = SIMD4(state.cameraYawOffsetDegrees, state.cameraPitchOffsetDegrees, state.roll, state.pitch)
        defer { previousCamera = camera; previousSun = state.solarAltitudeDegrees }
        let moving = (previousCamera.map { $0 != camera } ?? false)
            || (previousSun.map { $0 != state.solarAltitudeDegrees } ?? false)
        let dynamic = SceneCadence.needsMotion(state)
        guard moving || dynamic != dynamicWeather else { return }
        dynamicWeather = dynamic
        if moving {
            lastMovement = CACurrentMediaTime()
            if relaxTask == nil {
                relaxTask = Task { @MainActor [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 650_000_000)
                        guard let self, !Task.isCancelled else { return }
                        if CACurrentMediaTime() - self.lastMovement >= 0.6 {
                            self.relaxTask = nil
                            self.refreshCadence()
                            return
                        }
                    }
                }
            }
        }
        refreshCadence()
    }

    private func refreshCadence() {
        let rate = homeSurface ? 15 : SceneCadence.fps(limited: limited, active: dynamicWeather || relaxTask != nil)
        if preferredFramesPerSecond != rate { preferredFramesPerSecond = rate }
    }

    func configureBudget() {
        autoResizeDrawable = false
        for name in [ProcessInfo.thermalStateDidChangeNotification, .NSProcessInfoPowerStateDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(adjustBudget),
                                                   name: name, object: nil)
        }
        applyBudget()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc nonisolated private func adjustBudget() {
        Task { @MainActor [weak self] in self?.applyBudget() }
    }

    private func applyBudget() {
        let info = ProcessInfo.processInfo
        limited = info.isLowPowerModeEnabled || info.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        refreshCadence()
        pixelLimit = limited ? 480 : (homeSurface ? 540 : 800)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        let scale = min(contentScaleFactor, pixelLimit / min(bounds.width, bounds.height),
                        1500 / max(bounds.width, bounds.height))
        let target = CGSize(width: (bounds.width * scale).rounded(),
                            height: (bounds.height * scale).rounded())
        if drawableSize != target {
            drawableSize = target
            if enableSetNeedsDisplay { setNeedsDisplay() }
        }
    }
}

/// 监听自身是否挂到 window（SwiftUI 移出屏时能立刻暂停 DisplayLink）。
final class AtmosphereMTKView: WeatherRenderSurface {
    var onWindowVisibilityChange: ((Bool) -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowVisibilityChange?(window != nil)
    }
}

struct AtmosphereRendererView: UIViewRepresentable {
    let state: AtmosphereVisualState

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.homeRenderPolicy) private var homePolicy
    @AppStorage("zs.weather.stillScene") private var stillScene = false

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> AtmosphereMTKView {
        let mtkView = AtmosphereMTKView(frame: .zero,
                                        device: MTLCreateSystemDefaultDevice())
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.homeSurface = homePolicy != nil
        mtkView.configureBudget()
        mtkView.track(state)
        mtkView.isOpaque = state.terrainBlendStart <= 0
        mtkView.backgroundColor = .clear
        mtkView.isMultipleTouchEnabled = false
        mtkView.contentMode = .scaleAspectFill
        mtkView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)

        if let device = mtkView.device {
            let renderer = AtmosphereRenderer(device: device, state: state)
            mtkView.delegate = renderer
            context.coordinator.renderer = renderer
        }
        context.coordinator.animated = !reduceMotion && !stillScene && homePolicy?.constrained != true
        context.coordinator.attach(view: mtkView)
        context.coordinator.setSceneActive(scenePhase == .active && homePolicy?.scrolling != true)
        mtkView.onWindowVisibilityChange = { [weak coordinator = context.coordinator] visible in
            coordinator?.setWindowVisible(visible)
        }
        return mtkView
    }

    func updateUIView(_ uiView: AtmosphereMTKView, context: Context) {
        uiView.isOpaque = state.terrainBlendStart <= 0
        uiView.track(state)
        context.coordinator.animated = !reduceMotion && !stillScene && homePolicy?.constrained != true
        let changed = context.coordinator.renderer?.update(state: state) == true
        context.coordinator.setSceneActive(scenePhase == .active && homePolicy?.scrolling != true)
        if changed { context.coordinator.invalidate() }
    }

    static func dismantleUIView(_ uiView: AtmosphereMTKView, coordinator: Coordinator) {
        coordinator.teardown()
        uiView.onWindowVisibilityChange = nil
        uiView.delegate = nil
        uiView.isPaused = true
    }

    @MainActor
    final class Coordinator: NSObject {
        weak var view: AtmosphereMTKView?
        var renderer: AtmosphereRenderer?
        var animated = true
        private var rendering = false
        private var continuous = false
        private var sceneIsActive = true
        private var appIsActive = true
        private var windowIsVisible = false
        private var observers: [NSObjectProtocol] = []

        func attach(view: AtmosphereMTKView) {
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
            let shouldRender = AtmosphereRenderGate.shouldRender(isVisible: windowIsVisible,
                                                                  sceneIsActive: sceneIsActive,
                                                                  appIsActive: appIsActive)
            let running = shouldRender && animated
            guard rendering != shouldRender || continuous != running || view?.enableSetNeedsDisplay != !running else { return }
            rendering = shouldRender
            continuous = running
            renderer?.isActive = rendering
            view?.isPaused = !continuous
            view?.enableSetNeedsDisplay = !continuous
            #if DEBUG
            if let view, view.homeSurface, ProcessInfo.processInfo.arguments.contains("-homeRenderProbe") {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("home-render.txt")
                let line = "visible=\(windowIsVisible) scene=\(sceneIsActive) app=\(appIsActive) paused=\(view.isPaused) fps=\(view.preferredFramesPerSecond)\n"
                let previous = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                try? (String(previous.suffix(4096)) + line).write(to: url, atomically: true, encoding: .utf8)
            }
            #endif
            invalidate()
        }

        func invalidate() {
            if rendering && !continuous { view?.setNeedsDisplay() }
        }

        func teardown() {
            let center = NotificationCenter.default
            for observer in observers {
                center.removeObserver(observer)
            }
            observers.removeAll()
            renderer?.isActive = false
        }
    }
}
