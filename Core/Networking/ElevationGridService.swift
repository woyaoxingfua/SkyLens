//
//  ElevationGridService.swift
//  Core / Networking  [App + Widget 共用]
//
//  Open-Meteo `/v1/elevation` 规则高程网格服务：
//  一次批量 GET 拉取 9×9（81 点）真实 DEM 高程矩阵，按 0.05° 格网本地缓存 30 天。
//  同时提供纯函数确定性 `fallbackGrid(...)` 供首帧零延迟或离线回退。
//
//  Core 纪律：仅 import Foundation；now 注入；不读凭据；无 try! / fatalError / as!。
//

import Foundation

/// 规则 DEM 高程网格（行优先：北→南，列：西→东）。
struct ElevationGrid: Codable, Equatable, Sendable {
    var rows: Int
    var columns: Int
    var centerLatitude: Double
    var centerLongitude: Double
    var spanKilometers: Double
    /// 行优先高程值（米），长度等于 rows * columns，保证全部有限。
    var elevations: [Double]
    var minElevation: Double
    var maxElevation: Double
    /// 采样写入时刻（追加在末尾，可选，默认 nil）。
    var sampledAt: Date? = nil
}

/// 规则 DEM 高程网格服务（actor 串行化缓存读写）。
actor ElevationGridService {

    /// 共享默认实例（单测请使用 `init(session:defaults:)` 注入隔离依赖）。
    static let shared = ElevationGridService()

    /// 接口地址。
    static let endpoint = "https://api.open-meteo.com/v1/elevation"
    /// 默认网格边长（9×9 = 81 点，兼容 Open-Meteo 单次批量 GET）。
    static let defaultSize = 9
    /// 默认覆盖跨度（公里）。
    static let defaultSpanKilometers: Double = 14.0
    /// 缓存格网边长（度，约 5km）。
    static let gridStep: Double = 0.05
    /// 缓存有效期（秒，30 天）。
    static let cacheTTL: TimeInterval = 30 * 24 * 3600

    private let session: URLSession
    private let defaults: UserDefaults
    private let cacheKeyPrefix = "zs.weather.elevationDemGrid.v1."

    init(session: URLSession = .shared, defaults: UserDefaults = .standard) {
        self.session = session
        self.defaults = defaults
    }

    // MARK: - 格网键 / 采样坐标 / URL

    /// 0.05° 格网缓存键（非有限坐标回退为 0）。
    nonisolated static func gridKey(latitude: Double, longitude: Double) -> String {
        let safeLat = latitude.isFinite ? latitude : 0
        let safeLon = longitude.isFinite ? longitude : 0
        let latCell = Int((safeLat / gridStep).rounded())
        let lonCell = Int((safeLon / gridStep).rounded())
        return "\(latCell)_\(lonCell)"
    }

    /// 经度归一化到 [-180, 180]。
    nonisolated private static func normalizedLongitude(_ value: Double) -> Double {
        let remainder = value.truncatingRemainder(dividingBy: 360.0)
        var wrapped = remainder
        if wrapped > 180.0 { wrapped -= 360.0 }
        if wrapped < -180.0 { wrapped += 360.0 }
        return wrapped
    }

    /// 生成 `size × size` 规则经纬度网格（行：北→南，列：西→东）。
    nonisolated static func sampleCoordinates(latitude: Double,
                                              longitude: Double,
                                              spanKilometers: Double = defaultSpanKilometers,
                                              size: Int = defaultSize)
        -> [(latitude: Double, longitude: Double)] {
        let safeSize = Swift.max(2, size)
        let safeSpan = (spanKilometers.isFinite && spanKilometers > 0) ? spanKilometers : defaultSpanKilometers
        let centerLat = latitude.isFinite ? Swift.max(-85.0, Swift.min(85.0, latitude)) : 0
        let centerLon = longitude.isFinite ? normalizedLongitude(longitude) : 0

        let latHalfDeg = (safeSpan * 0.5) / 111.32
        let cosLat = Swift.max(0.1, cos(centerLat * .pi / 180.0))
        let lonHalfDeg = (safeSpan * 0.5) / (111.32 * cosLat)

        var coordinates: [(latitude: Double, longitude: Double)] = []
        coordinates.reserveCapacity(safeSize * safeSize)
        let denom = Double(safeSize - 1)

        for row in 0..<safeSize {
            let v = Double(row) / denom
            let sampleLat = Swift.max(-85.0, Swift.min(85.0, centerLat + latHalfDeg * (1.0 - 2.0 * v)))
            for col in 0..<safeSize {
                let u = Double(col) / denom
                let sampleLon = normalizedLongitude(centerLon + lonHalfDeg * (2.0 * u - 1.0))
                coordinates.append((sampleLat, sampleLon))
            }
        }
        return coordinates
    }

    /// 构造批量高程请求 URL（非法或非有限经纬度返回 nil）。
    nonisolated static func url(latitude: Double,
                                longitude: Double,
                                spanKilometers: Double = defaultSpanKilometers,
                                size: Int = defaultSize) -> URL? {
        guard latitude.isFinite, longitude.isFinite,
              (-90.0...90.0).contains(latitude),
              (-180.0...180.0).contains(longitude) else {
            return nil
        }
        let coords = sampleCoordinates(latitude: latitude,
                                       longitude: longitude,
                                       spanKilometers: spanKilometers,
                                       size: size)
        let posix = Locale(identifier: "en_US_POSIX")
        let latText = coords.map { String(format: "%.4f", locale: posix, $0.latitude) }
            .joined(separator: ",")
        let lonText = coords.map { String(format: "%.4f", locale: posix, $0.longitude) }
            .joined(separator: ",")
        var components = URLComponents(string: endpoint)
        components?.queryItems = [
            URLQueryItem(name: "latitude", value: latText),
            URLQueryItem(name: "longitude", value: lonText)
        ]
        return components?.url
    }

    // MARK: - 网格构建与离线确定性回退

    /// 将原始响应数组整理为完备的 `ElevationGrid`（缺失/非有限值使用有效均值兜底）。
    nonisolated static func buildGrid(latitude: Double,
                                      longitude: Double,
                                      spanKilometers: Double = defaultSpanKilometers,
                                      size: Int = defaultSize,
                                      rawElevations: [Double?],
                                      sampledAt: Date? = nil) -> ElevationGrid {
        let safeSize = Swift.max(2, size)
        let totalCells = safeSize * safeSize
        let safeLat = latitude.isFinite ? Swift.max(-85.0, Swift.min(85.0, latitude)) : 0
        let safeLon = longitude.isFinite ? normalizedLongitude(longitude) : 0
        let safeSpan = (spanKilometers.isFinite && spanKilometers > 0) ? spanKilometers : defaultSpanKilometers

        let finiteSamples = rawElevations.compactMap { $0 }.filter { $0.isFinite }
        let fallbackValue: Double
        if finiteSamples.isEmpty {
            fallbackValue = 0
        } else {
            let sum = finiteSamples.reduce(0.0, +)
            fallbackValue = sum / Double(finiteSamples.count)
        }

        var cleaned: [Double] = []
        cleaned.reserveCapacity(totalCells)
        for index in 0..<totalCells {
            if index < rawElevations.count,
               let candidate = rawElevations[index],
               candidate.isFinite {
                cleaned.append(candidate)
            } else {
                cleaned.append(fallbackValue)
            }
        }

        let lowElev = cleaned.min() ?? 0
        let highElev = cleaned.max() ?? lowElev
        return ElevationGrid(
            rows: safeSize,
            columns: safeSize,
            centerLatitude: safeLat,
            centerLongitude: safeLon,
            spanKilometers: safeSpan,
            elevations: cleaned,
            minElevation: lowElev,
            maxElevation: Swift.max(lowElev, highElev),
            sampledAt: sampledAt
        )
    }

    /// 离线 / 首帧零延迟确定性高程网格：依据真实海拔、局部高差与主峰方位角合成平滑山体。
    nonisolated static func fallbackGrid(latitude: Double,
                                         longitude: Double,
                                         elevation: Double,
                                         relief: Double,
                                         bearing: Double,
                                         size: Int = defaultSize) -> ElevationGrid {
        let safeSize = Swift.max(2, size)
        let safeLat = latitude.isFinite ? Swift.max(-85.0, Swift.min(85.0, latitude)) : 0
        let safeLon = longitude.isFinite ? normalizedLongitude(longitude) : 0
        let baseElev = elevation.isFinite ? elevation : 0
        let safeRelief = (relief.isFinite && relief > 0) ? relief : 0
        let bearingRad = (bearing.isFinite ? bearing : 0) * .pi / 180.0

        // 主峰位置沿着主峰方位角落在中后景，增强视觉纵深。
        let peakX = sin(bearingRad) * 0.42
        let peakZ = -cos(bearingRad) * 0.42
        let sideX = -sin(bearingRad + 1.15) * 0.58
        let sideZ = cos(bearingRad + 1.15) * 0.36
        let seedPhase = (safeLat * 0.13 + safeLon * 0.07)
        let denom = Double(safeSize - 1)

        var rawHeights: [Double] = []
        rawHeights.reserveCapacity(safeSize * safeSize)

        for row in 0..<safeSize {
            let nz = (Double(row) / denom) * 2.0 - 1.0
            for col in 0..<safeSize {
                let nx = (Double(col) / denom) * 2.0 - 1.0
                if safeRelief <= 0.001 {
                    let gentle = sin(nx * 2.2 + seedPhase) * cos(nz * 1.9 - seedPhase) * 0.8
                    rawHeights.append(gentle)
                } else {
                    let dx1 = nx - peakX
                    let dz1 = nz - peakZ
                    let primary = exp(-(dx1 * dx1 + dz1 * dz1) / 0.34)

                    let dx2 = nx - sideX
                    let dz2 = nz - sideZ
                    let secondary = 0.55 * exp(-(dx2 * dx2 + dz2 * dz2) / 0.42)

                    let ridgeWave = 0.16 * (sin(nx * 3.1 + nz * 1.4 + seedPhase) * 0.5 + 0.5)
                    let valleyCut = 0.12 * exp(-(nx * nx + (nz - 0.55) * (nz - 0.55)) / 0.25)
                    let combined = primary + secondary + ridgeWave - valleyCut
                    rawHeights.append(combined)
                }
            }
        }

        var heights: [Double] = []
        heights.reserveCapacity(rawHeights.count)
        if safeRelief <= 0.001 {
            for item in rawHeights {
                heights.append(baseElev + item)
            }
        } else {
            let lowRaw = rawHeights.min() ?? 0
            let highRaw = rawHeights.max() ?? 1
            let rawSpan = Swift.max(1e-6, highRaw - lowRaw)
            for item in rawHeights {
                let normalized = (item - lowRaw) / rawSpan
                heights.append(baseElev + normalized * safeRelief)
            }
        }

        let lowElev = heights.min() ?? baseElev
        let highElev = heights.max() ?? baseElev
        return ElevationGrid(
            rows: safeSize,
            columns: safeSize,
            centerLatitude: safeLat,
            centerLongitude: safeLon,
            spanKilometers: defaultSpanKilometers,
            elevations: heights,
            minElevation: lowElev,
            maxElevation: Swift.max(lowElev, highElev),
            sampledAt: nil
        )
    }

    // MARK: - 网络取数与 30 天本地缓存

    /// 拉取真实 DEM 高程网格；命中未过期格网缓存时直接返回，不发网络请求。
    func fetch(latitude: Double,
               longitude: Double,
               spanKilometers: Double = defaultSpanKilometers,
               now: Date) async throws -> ElevationGrid {
        let key = cacheKeyPrefix + Self.gridKey(latitude: latitude, longitude: longitude)
        if let cached = loadCache(key: key, now: now),
           abs(cached.centerLatitude - latitude) < 0.000001,
           abs(cached.centerLongitude - longitude) < 0.000001,
           cached.spanKilometers == spanKilometers {
            return cached
        }
        guard let requestURL = Self.url(latitude: latitude,
                                        longitude: longitude,
                                        spanKilometers: spanKilometers,
                                        size: Self.defaultSize) else {
            throw WeatherError.badURL
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(from: requestURL)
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
        let rawList = dto.elevation ?? []
        let validSamples = rawList.compactMap { $0 }.filter { $0.isFinite }
        guard !validSamples.isEmpty else {
            throw WeatherError.dataMissing("高程网格接口未返回有效数据")
        }
        let grid = Self.buildGrid(latitude: latitude,
                                  longitude: longitude,
                                  spanKilometers: spanKilometers,
                                  size: Self.defaultSize,
                                  rawElevations: rawList,
                                  sampledAt: now)
        saveCache(grid, key: key)
        return grid
    }

    private func loadCache(key: String, now: Date) -> ElevationGrid? {
        guard let data = defaults.data(forKey: key),
              let grid = try? JSONDecoder().decode(ElevationGrid.self, from: data),
              grid.rows >= 2,
              grid.columns >= 2,
              grid.elevations.count == grid.rows * grid.columns else {
            return nil
        }
        if let sampledAt = grid.sampledAt,
           now.timeIntervalSince(sampledAt) > Self.cacheTTL {
            return nil
        }
        return grid
    }

    private func saveCache(_ grid: ElevationGrid, key: String) {
        guard let data = try? JSONEncoder().encode(grid) else { return }
        defaults.set(data, forKey: key)
    }
}
