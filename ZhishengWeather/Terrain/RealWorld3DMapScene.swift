import SwiftUI
import MapKit

struct RealWorld3DMapScene: View, TerrainSceneRendering {
    static let mode = TerrainEngineMode.a
    let site: TerrainSite
    let state: AtmosphereVisualState
    let style: TerrainMapStyle

    @State private var mounted = false
    @State private var ready = false
    @State private var slow = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let light = TerrainLighting(state, style: style)
        ZStack {
            // 给切换栏先提交一帧。短时间连续切换时，离开后不再创建地图。
            if !ready {
                LinearGradient(colors: [light.tint, light.fog, light.tint],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                VStack {
                    Text(slow ? "地图加载较慢，可切换地景或地图风格" : "正在载入航拍地图")
                        .font(.caption)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(.black.opacity(0.4), in: Capsule())
                    Spacer()
                }
                .padding(.top, 112)
            }
            if mounted {
                AerialMapView(site: site, state: state, style: style) {
                    guard !ready else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24)) { ready = true }
                }
                .opacity(ready ? 1 : 0.01)
            }
        }
        .task {
            do {
                try await Task.sleep(for: .milliseconds(180))
                mounted = true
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
    let onReady: () -> Void

    struct AppliedCamera: Equatable {
        let latitude: Double
        let longitude: Double
        let distance: Double
        let pitch: Double
        let heading: Double
    }

    @MainActor final class Coordinator: NSObject, MKMapViewDelegate {
        var style: TerrainMapStyle?
        var camera: AppliedCamera?
        var retried = false
        var onReady: (() -> Void)?
        #if DEBUG
        var lastDiagnostic = ""
        #endif

        func apply(_ plan: AppliedCamera, to map: MKMapView) {
            let target = CLLocationCoordinate2D(latitude: plan.latitude, longitude: plan.longitude)
            let desired = MKMapCamera(lookingAtCenter: target, fromDistance: plan.distance,
                                      pitch: plan.pitch, heading: plan.heading)
            map.setCamera(desired, animated: false)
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
                apply(camera, to: map)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView(frame: .zero)
        context.coordinator.onReady = onReady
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
        if cache.style != style {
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
        // 固定航拍基准，忽略传感器微抖。只响应显式手势。
        let finalPitch = min(58, max(0, 36 + pitchOffset))
        let finalDistance = basePlan.distance
        let plan = AppliedCamera(latitude: basePlan.latitude,
                                 longitude: basePlan.longitude,
                                 distance: finalDistance,
                                 pitch: (finalPitch * 4).rounded() / 4,
                                 heading: (finalHeading * 4).rounded() / 4)
        guard plan != cache.camera else { return }
        cache.camera = plan
        cache.apply(plan, to: map)
    }

    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) {
        map.delegate = nil
        coordinator.camera = nil
        coordinator.onReady = nil
    }
}
