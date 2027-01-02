//
//  LocationProvider.swift
//  ZhishengWeather（主 App target）
//
//  CoreLocation 封装：请求「使用期间」授权 → 取坐标 → 失败/拒绝/超时回落北京。
//  双超时：等用户在授权弹窗作答 60s（authorizationTimeout）、已授权后等定位结果 5s
//  （locationTimeout）；绝不循环弹窗、绝不崩溃。
//

import Foundation
import CoreLocation

/// 反地理编码得到的可发送地址分量（CLPlacemark 仅在回调内读取，不跨任务传递）。
private struct ReverseGeocodedAddress: Sendable {
    let country: String?
    let administrativeArea: String?
    let locality: String?
    let subLocality: String?
    let street: String?

    init?(placemark: CLPlacemark) {
        let country = Self.cleaned(placemark.country)
        let admin = Self.cleaned(placemark.administrativeArea)
        let locality = Self.cleaned(placemark.locality)
        let subLocality = Self.cleaned(placemark.subLocality)
        let candidates = [placemark.thoroughfare, placemark.name]
            .compactMap(Self.cleaned)
            .filter { candidate in
                candidate != locality && candidate != subLocality && candidate != admin
            }
        let street = candidates.first
        guard country != nil || admin != nil || locality != nil
                || subLocality != nil || street != nil else { return nil }
        self.country = country
        self.administrativeArea = admin
        self.locality = locality
        self.subLocality = subLocality
        self.street = street
    }

    func applied(to base: LocationInfo) -> LocationInfo {
        LocationInfo(name: base.name,
                     latitude: base.latitude,
                     longitude: base.longitude,
                     isFallback: base.isFallback,
                     country: country,
                     administrativeArea: administrativeArea,
                     locality: locality,
                     subLocality: subLocality,
                     street: street)
    }

    private static func cleaned(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// 反地理编码准入与缓存策略（纯函数，供单测钉住边界）。
struct ReverseGeocodingCachePolicy {
    /// 超过该水平精度（米）的定位只保留真实坐标，不猜街道。
    static let maxHorizontalAccuracy: Double = 100
    /// 完整街道结果可复用的最大位移（米）。
    static let reuseRadius: Double = 200

    static func acceptsAccuracy(_ accuracy: Double) -> Bool {
        accuracy.isFinite && accuracy >= 0 && accuracy <= maxHorizontalAccuracy
    }

    static func shouldCache(street: String?, accuracy: Double) -> Bool {
        guard acceptsAccuracy(accuracy), let street else { return false }
        return !street.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func canReuse(distance: Double, cachedStreet: String?) -> Bool {
        guard distance.isFinite, distance >= 0, distance <= reuseRadius,
              let cachedStreet else { return false }
        return !cachedStreet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// 持有一次 CLGeocoder 请求，供超时/取消路径真正取消后台反查。
private final class GeocodeOperation: @unchecked Sendable {
    let geocoder = CLGeocoder()

    func cancel() {
        geocoder.cancelGeocode()
    }
}

/// 一次性恢复 CheckedContinuation 的线程安全盒（回调 / 取消 / 超时三路竞争，只恢复一次）。
private final class GeocodeResumeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<ReverseGeocodedAddress?, Never>?
    private var finished = false

    func install(_ continuation: CheckedContinuation<ReverseGeocodedAddress?, Never>) {
        lock.lock()
        if finished {
            lock.unlock()
            continuation.resume(returning: nil)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func resume(_ value: ReverseGeocodedAddress?) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: value)
    }
}

@MainActor
final class LocationProvider: NSObject, CLLocationManagerDelegate {

    /// 最近一次解析到的位置（默认北京）。
    private(set) var current: LocationInfo = .beijing

    /// 最近一次定位请求的**结果分类**（本轮新增）。
    ///
    /// 定位层只如实记录事实；「要不要提示用户」由 Core 的
    /// `FaultDomain.classify(locationOutcome:)` 纯裁定（可单测）。
    private(set) var lastOutcome: LocationOutcome = .authorized

    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<LocationInfo, Never>?
    private var pending: [CheckedContinuation<LocationInfo, Never>] = []
    private var timeoutTask: Task<Void, Never>?
    /// 每次新的定位请求推进；迟到的反地理编码结果不得回写新请求。
    private var activeRequestSerial: Int = 0
    /// 最近一次成功反地理编码缓存（500m 内复用，避免每次刷新重复解析）。
    private var cachedAddress: (coordinate: CLLocation, address: ReverseGeocodedAddress)?

    /// 已授权后等待一次定位结果的超时（秒）。正常 <1s 返回，5s 足够。
    private let locationTimeout: TimeInterval = 5
    /// 反地理编码独立短超时（秒，明确字面量便于核对）：不阻塞定位返回。
    private let geocodeTimeout: TimeInterval = 2.5
    /// 反地理编码独立短超时（秒）：超时/失败不阻塞定位返回，回退“当前位置”。
    private var geocodeTimeoutNanoseconds: UInt64 { UInt64(geocodeTimeout * 1_000_000_000) }

    /// 等待用户在授权弹窗上作答的超时（秒）。
    /// 用户读弹窗常常超过 5 秒，故给足余量；授权结果无论如何都会经
    /// `locationManagerDidChangeAuthorization` 回调，该超时只是「用户始终未作答」的兜底网。
    private let authorizationTimeout: TimeInterval = 60

    override init() {
        super.init()
        manager.delegate = self
        // 十米级精度：街道级展示需要足够精细的坐标（仍由系统按可用硬件自动降级）。
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
    }

    /// 请求一次位置；授权被拒 / 失败 / 超时均回落 `.beijing`，保证不挂起。
    ///
    /// 三条互斥路径（避免首次启动恒回落北京）：
    /// - 已拒绝 / 受限：直接返回北京；
    /// - 未决定：**只弹授权窗、不请求定位**（此刻请求必然 kCLErrorDenied，
    ///   会提前消费 continuation）；真正的定位由
    ///   `locationManagerDidChangeAuthorization` 的已授权分支发起；
    /// - 已授权：直接请求定位。
    func requestLocation() async -> LocationInfo {
        if continuation != nil {
            return await withCheckedContinuation { pending.append($0) }
        }
        switch manager.authorizationStatus {
        case .denied, .restricted:
            timeoutTask?.cancel()
            timeoutTask = nil
            activeRequestSerial &+= 1
            current = .beijing
            lastOutcome = .denied
            return .beijing

        case .notDetermined:
            // 仅触发授权弹窗。此刻调用 requestLocation() 必然失败（kCLErrorDenied），
            // 会提前消费 continuation，导致首次启动恒显示北京。
            // 真正的定位请求由 locationManagerDidChangeAuthorization 的已授权分支发起。
            activeRequestSerial &+= 1
            return await withCheckedContinuation { (continuation: CheckedContinuation<LocationInfo, Never>) in
                self.continuation = continuation
                self.startTimeout(after: self.authorizationTimeout)
                self.manager.requestWhenInUseAuthorization()
            }

        default:
            activeRequestSerial &+= 1
            return await withCheckedContinuation { (continuation: CheckedContinuation<LocationInfo, Never>) in
                self.continuation = continuation
                self.startTimeout(after: self.locationTimeout)
                self.manager.requestLocation()
            }
        }
    }

    // MARK: - Private

    /// 启动单次超时兜底；先取消上一个（防残留任务误触发），被取消时立即退出。
    private func startTimeout(after seconds: TimeInterval) {
        timeoutTask?.cancel()
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            // 超时 = 用户未作答 / 等不到定位结果 → undetermined（静默回落）。
            self?.finish(with: .beijing, outcome: .undetermined)
        }
    }

    /// 收敛结果：取消超时、记忆当前值与结果分类、恢复等待中的 continuation（幂等）。
    /// - Parameters:
    ///   - info: 解析出的位置。
    ///   - outcome: 本次定位的结果分类（供上层按故障域决定是否提示）。
    private func finish(with info: LocationInfo, outcome: LocationOutcome) {
        timeoutTask?.cancel()
        timeoutTask = nil
        current = info
        lastOutcome = outcome

        if let continuation {
            self.continuation = nil
            continuation.resume(returning: info)
            let waiting = pending
            pending.removeAll()
            for request in waiting { request.resume(returning: info) }
        }
    }

    // MARK: - CLLocationManagerDelegate

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last,
              last.horizontalAccuracy >= 0,
              abs(last.timestamp.timeIntervalSinceNow) < 120,
              CLLocationCoordinate2DIsValid(last.coordinate) else { return }
        Task { @MainActor in
            guard self.continuation != nil else { return }
            let serial = self.activeRequestSerial
            // 已拿到有效坐标：先撤掉定位等待超时，再进入有独立 2.5s 上限的反地理编码。
            self.timeoutTask?.cancel()
            self.timeoutTask = nil
            let base = LocationInfo(name: "当前位置",
                                    latitude: last.coordinate.latitude,
                                    longitude: last.coordinate.longitude,
                                    isFallback: false)
            let enriched: LocationInfo
            if ReverseGeocodingCachePolicy.acceptsAccuracy(last.horizontalAccuracy) {
                enriched = await self.enrich(base: base,
                                             coordinate: last,
                                             accuracy: last.horizontalAccuracy)
            } else {
                enriched = base
            }
            // 反查期间若超时结束或用户已发起下一次请求，丢弃本次迟到结果。
            guard self.continuation != nil, self.activeRequestSerial == serial else { return }
            self.finish(with: enriched, outcome: .authorized)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            guard self.continuation != nil else { return }
            self.finish(with: .beijing, outcome: .failed)
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            switch status {
            case .authorizedWhenInUse, .authorizedAlways:
                // 授权刚就绪：把「等用户作答」的长超时换成「等定位结果」的短超时。
                // 仅在确有悬挂的 continuation 时才请求定位 —— delegate 在 init 阶段
                // 就会被回调一次（携带当前授权态），不能产生无人接收的请求/反查。
                guard self.continuation != nil else { return }
                self.startTimeout(after: self.locationTimeout)
                manager.requestLocation()
            case .denied, .restricted:
                if self.continuation != nil {
                    self.finish(with: .beijing, outcome: .denied)
                } else {
                    self.timeoutTask?.cancel()
                    self.timeoutTask = nil
                    self.current = .beijing
                    self.lastOutcome = .denied
                }
            default:
                break
            }
        }
    }

    // MARK: - 反地理编码（独立短超时 + 500m 缓存）

    /// 解析行政区划与街道；失败/超时/离线一律回退 base（真实经纬度 + “当前位置”）。
    private func enrich(base: LocationInfo,
                        coordinate: CLLocation,
                        accuracy: Double) async -> LocationInfo {
        // 只复用含街道、且位移很小的完整解析；缺街道的部分结果不缓存，
        // 否则附近换街或首次缺字段会永久无法补全。
        if let cachedAddress,
           ReverseGeocodingCachePolicy.canReuse(
               distance: cachedAddress.coordinate.distance(from: coordinate),
               cachedStreet: cachedAddress.address.street
           ) {
            return cachedAddress.address.applied(to: base)
        }
        guard let address = await reverseGeocodeWithTimeout(coordinate) else {
            return base
        }
        if ReverseGeocodingCachePolicy.shouldCache(street: address.street, accuracy: accuracy) {
            cachedAddress = (coordinate, address)
        }
        return address.applied(to: base)
    }

    /// CLGeocoder 反地理编码与独立超时赛跑；任一先完成即返回，取消另一路。
    private func reverseGeocodeWithTimeout(_ location: CLLocation) async -> ReverseGeocodedAddress? {
        let timeout = geocodeTimeoutNanoseconds
        return await withTaskGroup(of: ReverseGeocodedAddress?.self) { group in
            group.addTask {
                let box = GeocodeResumeBox()
                let operation = GeocodeOperation()
                let address: ReverseGeocodedAddress? = await withTaskCancellationHandler {
                    await withCheckedContinuation { (continuation: CheckedContinuation<ReverseGeocodedAddress?, Never>) in
                        box.install(continuation)
                        operation.geocoder.reverseGeocodeLocation(
                            location,
                            preferredLocale: Locale(identifier: "zh_CN")
                        ) { placemarks, error in
                            guard error == nil, let placemark = placemarks?.first else {
                                box.resume(nil)
                                return
                            }
                            box.resume(ReverseGeocodedAddress(placemark: placemark))
                        }
                    }
                } onCancel: {
                    operation.cancel()
                    box.resume(nil)
                }
                return address
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
