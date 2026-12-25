//
//  CaiyunProviding.swift
//  Core / Networking  [App + Widget 共用]
//
//  彩云天气取数协议 + actor 实现。凭据（Token）由 App 侧注入；
//  所有失败收敛为 WeatherError（401/403/429 由 PrimarySourceRouter 降级）。
//

import Foundation

/// 彩云 Token（纯值；Core 不读取存储）。
struct CaiyunCredentials: Equatable, Sendable {
    let token: String

    init(token: String) {
        self.token = token
    }
}

/// 彩云天气取数抽象（实况 / 分钟级降水 / 逐时 / 逐日 / 预警）。
protocol CaiyunProviding: Sendable {
    func fetchRealtime(latitude: Double, longitude: Double, now: Date) async throws -> DomesticRealtime?
    func fetchMinutely(latitude: Double, longitude: Double, now: Date) async throws -> [MinutelyPrecipitationPoint]?
    func fetchHourly(latitude: Double, longitude: Double, now: Date, timeZone: TimeZone) async throws -> [HourlyPoint]?
    func fetchDaily(latitude: Double, longitude: Double, now: Date, timeZone: TimeZone) async throws -> [DailyForecast]?
    func fetchAlerts(latitude: Double, longitude: Double, now: Date) async throws -> [OfficialWarningItem]?
}

/// 基于彩云天气 v2.6 的取数实现。
actor CaiyunService: CaiyunProviding {

    private let session: URLSession
    private let credentials: CaiyunCredentials?

    init(session: URLSession = .shared, credentials: CaiyunCredentials? = nil) {
        self.session = session
        self.credentials = credentials
    }

    func fetchRealtime(latitude: Double, longitude: Double, now: Date) async throws -> DomesticRealtime? {
        let data = try await fetch(kind: .realtime, latitude: latitude, longitude: longitude)
        let dto = try ResponseDecoding.decode(CaiyunRealtimeResponse.self, from: data)
        return CaiyunMapper.mapRealtime(dto)
    }

    func fetchMinutely(latitude: Double, longitude: Double, now: Date) async throws -> [MinutelyPrecipitationPoint]? {
        let data = try await fetch(kind: .minutely, latitude: latitude, longitude: longitude)
        let dto = try ResponseDecoding.decode(CaiyunMinutelyResponse.self, from: data)
        return CaiyunMapper.mapMinutely(dto, now: now)
    }

    func fetchHourly(latitude: Double, longitude: Double, now: Date, timeZone: TimeZone) async throws -> [HourlyPoint]? {
        let data = try await fetch(kind: .hourly, latitude: latitude, longitude: longitude)
        let dto = try ResponseDecoding.decode(CaiyunHourlyResponse.self, from: data)
        return CaiyunMapper.mapHourly(dto, now: now, timeZone: timeZone)
    }

    func fetchDaily(latitude: Double, longitude: Double, now: Date, timeZone: TimeZone) async throws -> [DailyForecast]? {
        let data = try await fetch(kind: .daily, latitude: latitude, longitude: longitude)
        let dto = try ResponseDecoding.decode(CaiyunDailyResponse.self, from: data)
        return CaiyunMapper.mapDaily(dto, now: now, timeZone: timeZone)
    }

    func fetchAlerts(latitude: Double, longitude: Double, now: Date) async throws -> [OfficialWarningItem]? {
        let data = try await fetch(kind: .alert, latitude: latitude, longitude: longitude)
        let dto = try ResponseDecoding.decode(CaiyunAlertResponse.self, from: data)
        return CaiyunMapper.mapAlerts(dto)
    }

    // MARK: - Private

    private func fetch(kind: CaiyunEndpointKind, latitude: Double, longitude: Double) async throws -> Data {
        guard let credentials else {
            throw WeatherError.dataMissing("未配置彩云天气 Token")
        }
        guard let url = CaiyunEndpoint.url(token: credentials.token,
                                           latitude: latitude,
                                           longitude: longitude,
                                           kind: kind) else {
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
        return data
    }
}
