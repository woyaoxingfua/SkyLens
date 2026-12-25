import SwiftUI
import MapKit

struct RealWorld3DMapScene: UIViewRepresentable, TerrainSceneRendering {
    static let mode = TerrainEngineMode.a
    let site: TerrainSite
    let state: AtmosphereVisualState
    let style: TerrainMapStyle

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
                                         bearing: site.bearing, roll: state.roll, tilt: state.pitch)
        let yawOffset = state.cameraYawOffsetDegrees.isFinite ? state.cameraYawOffsetDegrees : 0
        let pitchOffset = state.cameraPitchOffsetDegrees.isFinite ? state.cameraPitchOffsetDegrees : 0
        let rawHeading = (basePlan.heading + yawOffset).truncatingRemainder(dividingBy: 360)
        let finalHeading = rawHeading < 0 ? rawHeading + 360 : rawHeading
        // 默认俯仰再抬平 +4° 并拉近 18%，减少航拍过高的玩具感；手势可 45°~82° 自由仰俯。
        let finalPitch = min(82, max(45, basePlan.pitch + 4 + pitchOffset))
        let finalDistance = basePlan.distance * 0.82
        let plan = AppliedCamera(latitude: basePlan.latitude,
                                 longitude: basePlan.longitude,
                                 distance: finalDistance,
                                 pitch: finalPitch,
                                 heading: finalHeading)
        guard plan != cache.camera else { return }
        cache.camera = plan
        cache.apply(plan, to: map)
    }

    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) {
        map.delegate = nil
        coordinator.camera = nil
    }
}
