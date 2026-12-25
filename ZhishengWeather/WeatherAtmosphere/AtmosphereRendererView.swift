//
//  AtmosphereRendererView.swift
//  ZhishengWeather（主 App target）
//
//  SwiftUI ↔ MTKView 封装：状态驱动、可见性与前后台门闩自动暂停以省电。
//

import MetalKit
import SwiftUI
import UIKit

/// 监听自身是否挂到 window（SwiftUI 移出屏时能立刻暂停 DisplayLink）。
final class AtmosphereMTKView: MTKView {
    var onWindowVisibilityChange: ((Bool) -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowVisibilityChange?(window != nil)
    }
}

struct AtmosphereRendererView: UIViewRepresentable {
    let state: AtmosphereVisualState

    @Environment(\.scenePhase) private var scenePhase

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> AtmosphereMTKView {
        let mtkView = AtmosphereMTKView(frame: .zero,
                                        device: MTLCreateSystemDefaultDevice())
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.preferredFramesPerSecond = 30
        mtkView.isOpaque = state.terrainBlendStart == 0
        mtkView.backgroundColor = .clear
        mtkView.isMultipleTouchEnabled = false
        mtkView.contentMode = .scaleAspectFill
        mtkView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)

        if let device = mtkView.device {
            let renderer = AtmosphereRenderer(device: device, state: state)
            mtkView.delegate = renderer
            context.coordinator.renderer = renderer
        }
        context.coordinator.attach(view: mtkView)
        context.coordinator.setSceneActive(scenePhase == .active)
        mtkView.onWindowVisibilityChange = { [weak coordinator = context.coordinator] visible in
            coordinator?.setWindowVisible(visible)
        }
        return mtkView
    }

    func updateUIView(_ uiView: AtmosphereMTKView, context: Context) {
        uiView.isOpaque = state.terrainBlendStart == 0
        context.coordinator.renderer?.update(state: state)
        context.coordinator.setSceneActive(scenePhase == .active)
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
            view?.isPaused = !shouldRender
            renderer?.isActive = shouldRender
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
