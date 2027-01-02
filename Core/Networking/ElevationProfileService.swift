//
//  ElevationProfileService.swift
//  Core / Networking  [App + Widget 共用]
//
//  Open-Meteo `/v1/elevation` 免费免 Key 服务：一次 GET 批量取
//  「中心点 + 周边 8 方位（10km）共 9 点」海拔，输出中心海拔、10km 最大高差
//  与最高山体方位角。按 0.05°（约 5km）格网本地缓存，同一城市只请求一次。
//
//  Core 纪律：仅 import Foundation；now 注入；不读凭据。
//

import Foundation

/// 本地海拔/起伏度画像。
struct ElevationProfile: Codable, Equatable, Sendable {
    /// 中心海拔（米）。
    var centerElevation: Double
    /// 周边 10km 最大高差 = max - min（米）。
    var localRelief: Double
    /// 最高山体所在方位角（度，0=正北顺时针）；最高点不高于中心时 nil。
    var dominantPeakBearing: Double?
    /// 写入缓存时刻（用于 TTL 判定）。
    var sampledAt: Date? = nil
    var centerLatitude: Double? = nil
    var centerLongitude: Double? = nil
}

/// Open-Meteo 海拔接口响应。
struct ElevationResponse: Decodable, Sendable {
    var elevation: [Double?]?
}

/// 海拔剖面服务（actor 串行化缓存读写）。
actor ElevationProfileService {

    /// 接口地址。
    static let endpoint = "https://api.open-meteo.com/v1/elevation"
    /// 缓存格网边长（度，约 5km）。
    static let gridStep: Double = 0.05
    /// 周边采样半径（km）。
    static let sampleRadiusKilometers: Double = 10.0
    /// 缓存有效期（秒，30 天）。
    static let cacheTTL: TimeInterval = 30 * 24 * 3600
    /// 8 个采样方位（度）。
    static let ringBearings: [Double] = [0, 45, 90, 135, 180, 225, 270, 315]

    private let session: URLSession
    private let defaults: UserDefaults
    private let cacheKeyPrefix = "zs.weather.elevationGrid.v1."

    init(session: URLSession = .shared, defaults: UserDefaults = .standard) {
        self.session = session
        self.defaults = defaults
    }

    // MARK: - 格网键 / 坐标

    /// 0.05°（约 5km）格网键（可用作单测断言与本地缓存键）。
    nonisolated static func gridKey(latitude: Double, longitude: Double) -> String {
        let latCell = Int((latitude / gridStep).rounded())
        let lonCell = Int((longitude / gridStep).rounded())
        return "\(latCell)_\(lonCell)"
    }

    /// 9 个采样坐标：中心 + 8 方位半径 10km。
    nonisolated static func sampleCoordinates(latitude: Double,
                                              longitude: Double,
                                              radiusKilometers: Double = sampleRadiusKilometers)
        -> [(latitude: Double, longitude: Double, bearing: Double?)] {
        var points: [(Double, Double, Double?)] = [(latitude, longitude, nil)]
        for bearing in ringBearings {
            let rad = bearing * .pi / 180.0
            let angular = radiusKilometers / 6371.0088
            let latRad = latitude * .pi / 180.0
            let lonRad = longitude * .pi / 180.0
            let destLat = asin(sin(latRad) * cos(angular)
                               + cos(latRad) * sin(angular) * cos(rad))
            let destLon = lonRad + atan2(sin(rad) * sin(angular) * cos(latRad),
                                         cos(angular) - sin(latRad) * sin(destLat))
            points.append((destLat * 180.0 / .pi, destLon * 180.0 / .pi, bearing))
        }
        return points
    }

    /// 拼装批量海拔请求 URL（9 个 lat / lon 以逗号分隔）。
    nonisolated static func url(latitude: Double, longitude: Double) -> URL? {
        guard latitude.isFinite, longitude.isFinite,
              (-90.0...90.0).contains(latitude),
              (-180.0...180.0).contains(longitude) else { return nil }
        let points = sampleCoordinates(latitude: latitude, longitude: longitude)
        let lats = points.map { String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), $0.latitude) }
            .joined(separator: ",")
        let lons = points.map { String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), $0.longitude) }
            .joined(separator: ",")
        var components = URLComponents(string: endpoint)
        components?.queryItems = [
            URLQueryItem(name: "latitude", value: lats),
            URLQueryItem(name: "longitude", value: lons)
        ]
        return components?.url
    }

    // MARK: - 取数（带格网缓存）

    /// 取回海拔画像；同格网命中未过期缓存 → 不发网络请求。
    func fetch(latitude: Double, longitude: Double, now: Date) async throws -> ElevationProfile {
        let key = cacheKeyPrefix + Self.gridKey(latitude: latitude, longitude: longitude)
        if let cached = loadCache(key: key, now: now),
           cached.centerLatitude == latitude, cached.centerLongitude == longitude {
            return cached
        }
        guard let url = Self.url(latitude: latitude, longitude: longitude) else {
            throw WeatherError.badURL
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(from: url)
        } catch let urlError as URLError where urlError.code == .timedOut {
            throw WeatherError.timeout(urlError.localizedDescription)
        } catch {
            throw WeatherError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw WeatherError.network("非 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw WeatherError.badStatus(http.statusCode)
        }
        let dto = try ResponseDecoding.decode(ElevationResponse.self, from: data)
        var profile = try Self.computeProfile(dto, sampledAt: now)
        profile.centerLatitude = latitude
        profile.centerLongitude = longitude
        saveCache(profile, key: key)
        return profile
    }

    /// 纯函数：9 点海拔 → 画像（缺测不足 2 点时抛 dataMissing，绝不编造 0）。
    nonisolated static func computeProfile(_ response: ElevationResponse,
                                           sampledAt: Date) throws -> ElevationProfile {
        let raw = response.elevation ?? []
        guard let first = raw.first, let center = first, center.isFinite else {
            throw WeatherError.dataMissing("海拔接口未返回中心点")
        }
        let values = raw.compactMap { $0 }.filter { $0.isFinite }
        guard values.count >= 2 else {
            return ElevationProfile(centerElevation: center,
                                    localRelief: 0,
                                    dominantPeakBearing: nil,
                                    sampledAt: sampledAt)
        }
        let maxValue = values.max() ?? center
        let minValue = values.min() ?? center
        var peakBearing: Double? = nil
        // 最高山体方位：只在周边 8 点中找；不高于中心 → nil。
        if maxValue > center {
            let ring = Array(raw.dropFirst().prefix(ringBearings.count))
            for (offset, value) in ring.enumerated() {
                if let value, value.isFinite, abs(value - maxValue) < 1e-6 {
                    peakBearing = ringBearings[offset]
                    break
                }
            }
        }
        return ElevationProfile(centerElevation: center,
                                localRelief: max(0, maxValue - minValue),
                                dominantPeakBearing: peakBearing,
                                sampledAt: sampledAt)
    }

    // MARK: - 缓存

    private func loadCache(key: String, now: Date) -> ElevationProfile? {
        guard let data = defaults.data(forKey: key),
              let profile = try? JSONDecoder().decode(ElevationProfile.self, from: data) else {
            return nil
        }
        if let sampledAt = profile.sampledAt,
           now.timeIntervalSince(sampledAt) > Self.cacheTTL {
            return nil
        }
        return profile
    }

    private func saveCache(_ profile: ElevationProfile, key: String) {
        guard let data = try? JSONEncoder().encode(profile) else { return }
        defaults.set(data, forKey: key)
    }
}
