import SwiftUI
import MapKit
import QuartzCore

struct RealWorld3DMapScene: View, TerrainSceneRendering {
    static let mode = TerrainEngineMode.a
    let site: TerrainSite
    let state: AtmosphereVisualState
    let style: TerrainMapStyle

    @State private var mounted = false
    @State private var ready = false
    @State private var slow = false
    @State private var loadFailed = false
    @State private var retryToken = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var siteKey: String {
        String(format: "%.4f,%.4f", site.latitude, site.longitude)
    }

    private var statusText: String {
        if loadFailed {
            return "航拍地图加载失败，弱网下可重试或切换 DEM 浮雕"
        }
        return slow ? "地图加载较慢，可切换地景或地图风格" : "正在载入航拍地图"
    }

    var body: some View {
        let light = TerrainLighting(state, style: style)
        ZStack {
            // 给切换栏先提交一帧。短时间连续切换时，离开后不再创建地图。
            if !ready {
                LinearGradient(colors: [light.tint, light.fog, light.tint],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            if mounted {
                AerialMapView(site: site, state: state, style: style, retryToken: retryToken, onReady: {
                    loadFailed = false
                    slow = false
                    guard !ready else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24)) { ready = true }
                }, onError: {
                    loadFailed = true
                    slow = true
                })
                .opacity(ready ? 1 : 0.01)
            }
            if !ready || loadFailed {
                VStack {
                    HStack(spacing: 8) {
                        Text(statusText)
                            .accessibilityIdentifier("aerial.loading")
                            .font(.caption)
                            .foregroundStyle(.white)
                            .lineLimit(2)
                        if loadFailed {
                            Button("重试") {
                                loadFailed = false
                                slow = false
                                ready = false
                                retryToken += 1
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(.white.opacity(0.22), in: Capsule())
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.black.opacity(loadFailed ? 0.56 : 0.40), in: Capsule())
                    Spacer()
                }
                .padding(.top, 112)
                .padding(.horizontal, 20)
            }
        }
        .onChange(of: siteKey) { _, _ in
            // 切换城市时立即重置加载态，避免旧城市 ready 状态误残留。
            ready = false
            slow = false
            loadFailed = false
        }
        .task(id: "\(siteKey)#\(retryToken)") {
            do {
                if !mounted {
                    try await Task.sleep(for: .milliseconds(180))
                    mounted = true
                }
                try await Task.sleep(for: .seconds(8))
                if !ready { slow = true }
            } catch { return }
        }
    }
}

private struct AerialMapView: UIViewRepresentable {
    let site: TerrainSite
    let state: AtmosphereVisualState
    let style: TerrainMapStyle
    let retryToken: Int
    let onReady: () -> Void
    let onError: () -> Void

    struct AppliedCamera: Equatable {
        let latitude: Double
        let longitude: Double
        let distance: Double
        let pitch: Double
        let heading: Double
    }

    @MainActor final class Coordinator: NSObject, MKMapViewDelegate {
        var style: TerrainMapStyle?
        var siteKey: String?
        var retryToken: Int = 0
        var camera: AppliedCamera?
        var retried = false
        var onReady: (() -> Void)?
        var onError: (() -> Void)?

        private static let minCameraInterval: CFTimeInterval = 1.0 / 30.0
        private var lastCameraAppliedAt: CFTimeInterval = 0
        private var pendingCamera: AppliedCamera?
        private var throttleTask: Task<Void, Never>?

        #if DEBUG
        var lastDiagnostic = ""
        #endif

        func apply(_ plan: AppliedCamera, to map: MKMapView, throttled: Bool = false) {
            if !throttled {
                throttleTask?.cancel()
                throttleTask = nil
                pendingCamera = nil
                commit(plan, to: map)
                return
            }
            let now = CACurrentMediaTime()
            if now - lastCameraAppliedAt >= Self.minCameraInterval {
                throttleTask?.cancel()
                throttleTask = nil
                pendingCamera = nil
                commit(plan, to: map)
                return
            }
            // 高频拖拽时执行 30Hz 节流并保留尾帧，避免取消在途瓦片引发闪跳。
            pendingCamera = plan
            guard throttleTask == nil else { return }
            throttleTask = Task { @MainActor [weak self, weak map] in
                try? await Task.sleep(for: .milliseconds(34))
                guard !Task.isCancelled, let self, let map, let latest = self.pendingCamera else { return }
                self.pendingCamera = nil
                self.throttleTask = nil
                self.commit(latest, to: map)
            }
        }

        private func commit(_ plan: AppliedCamera, to map: MKMapView) {
            lastCameraAppliedAt = CACurrentMediaTime()
            let target = CLLocationCoordinate2D(latitude: plan.latitude, longitude: plan.longitude)
            let desired = MKMapCamera(lookingAtCenter: target, fromDistance: plan.distance,
                                      pitch: plan.pitch, heading: plan.heading)
            map.setCamera(desired, animated: false)
        }

        func cancelPendingCamera() {
            throttleTask?.cancel()
            throttleTask = nil
            pendingCamera = nil
        }

        func mapViewDidFinishRenderingMap(_ map: MKMapView, fullyRendered: Bool) {
            guard let camera else { return }
            // 首帧可能只有 MapKit 灰色网格，等瓦片绘制完成再淡入。
            if fullyRendered, let onReady {
                self.onReady = nil
                Task { @MainActor [weak self] in
                    guard self?.camera != nil else { return }
                    onReady()
                }
            }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-terrainPreview") {
                let line = "pitch=\(map.camera.pitch) range=\(map.camera.centerCoordinateDistance) heading=\(map.camera.heading) full=\(fullyRendered)"
                guard line != lastDiagnostic else { return }
                lastDiagnostic = line
                try? line.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("terrain-camera.txt"),
                                atomically: true, encoding: .utf8)
            }
            #endif
            if !retried, abs(map.camera.pitch - camera.pitch) > 1 {
                retried = true
                apply(camera, to: map, throttled: false)
            }
        }

        func mapViewDidFailLoadingMap(_ map: MKMapView, withError error: Error) {
            Task { @MainActor [weak self] in
                self?.onError?()
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView(frame: .zero)
        context.coordinator.onReady = onReady
        context.coordinator.onError = onError
        map.delegate = context.coordinator
        map.isUserInteractionEnabled = false
        map.isScrollEnabled = false
        map.isZoomEnabled = false
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        map.showsCompass = false
        map.showsScale = false
        map.showsTraffic = false
        map.showsBuildings = true
        map.showsUserLocation = false
        map.accessibilityElementsHidden = true
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let cache = context.coordinator
        cache.onError = onError

        let newSiteKey = String(format: "%.4f,%.4f", site.latitude, site.longitude)
        let siteChanged = cache.siteKey != newSiteKey
        let retryRequested = cache.retryToken != retryToken
        let styleChanged = cache.style != style

        if siteChanged || retryRequested {
            cache.siteKey = newSiteKey
            cache.retryToken = retryToken
            cache.onReady = onReady
            cache.retried = false
            cache.camera = nil
        }

        // 热切换卫星/白模配置，复用现有 MKMapView 避免黑闪。
        if styleChanged || retryRequested {
            switch style {
            case .satellite:
                map.preferredConfiguration = MKImageryMapConfiguration(elevationStyle: .realistic)
            case .white:
                let config = MKStandardMapConfiguration(elevationStyle: .realistic, emphasisStyle: .muted)
                config.pointOfInterestFilter = .excludingAll
                config.showsTraffic = false
                map.preferredConfiguration = config
            }
            cache.style = style
            cache.camera = nil
            cache.retried = false
        }
        let appearance: UIUserInterfaceStyle = state.solarAltitudeDegrees < -4 ? .dark : .light
        if map.overrideUserInterfaceStyle != appearance { map.overrideUserInterfaceStyle = appearance }

        let basePlan = TerrainCameraPlan(latitude: site.latitude, longitude: site.longitude,
                                         relief: site.relief, elevation: site.elevation,
                                         bearing: site.bearing, roll: 0, tilt: 0)
        let yawOffset = state.cameraYawOffsetDegrees.isFinite ? state.cameraYawOffsetDegrees : 0
        let pitchOffset = state.cameraPitchOffsetDegrees.isFinite ? state.cameraPitchOffsetDegrees : 0
        let rawHeading = (basePlan.heading + yawOffset).truncatingRemainder(dividingBy: 360)
        let finalHeading = rawHeading < 0 ? rawHeading + 360 : rawHeading
        // 释放低空斜视航拍视角（56° 基准，手势俯仰 20°–68°），兼顾周边地貌纵深与天空过渡。
        let finalPitch = min(68, max(20, 56 + pitchOffset))
        let finalDistance = basePlan.distance
        let plan = AppliedCamera(latitude: site.latitude,
                                 longitude: site.longitude,
                                 distance: finalDistance,
                                 pitch: (finalPitch * 4).rounded() / 4,
                                 heading: (finalHeading * 4).rounded() / 4)
        guard plan != cache.camera else { return }
        let shouldThrottle = !siteChanged && !styleChanged && !retryRequested && cache.camera != nil
        cache.camera = plan
        cache.apply(plan, to: map, throttled: shouldThrottle)
    }

    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) {
        coordinator.cancelPendingCamera()
        map.delegate = nil
        coordinator.camera = nil
        coordinator.onReady = nil
        coordinator.onError = nil
    }
}
