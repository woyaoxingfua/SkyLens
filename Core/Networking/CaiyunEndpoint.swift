//
//  CaiyunEndpoint.swift
//  Core / Networking  [App + Widget 共用]
//
//  彩云天气 v2.6 请求地址拼装（Token 由 App 侧注入，Core 不读取凭据）。
//

import Foundation

/// 彩云端点类别（实况 / 分钟级降水 / 逐时 / 逐日 / 预警）。
enum CaiyunEndpointKind: String, CaseIterable, Sendable {
    case realtime
    case minutely
    case hourly
    case daily
    case alert
}

/// 彩云天气 URL 拼装器（纯函数，可单测）。
enum CaiyunEndpoint {

    static let baseURLString = "https://api.caiyunapp.com"
    static let apiVersion = "v2.6"

    /// 拼装指定能力的 URL；Token 为空 / 坐标非法 / 非有限 → nil。
    static func url(token: String,
                    latitude: Double,
                    longitude: Double,
                    kind: CaiyunEndpointKind,
                    baseURLString: String = CaiyunEndpoint.baseURLString) -> URL? {
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty,
              latitude.isFinite, longitude.isFinite,
              (-90.0...90.0).contains(latitude),
              (-180.0...180.0).contains(longitude),
              var components = URLComponents(string: baseURLString) else {
            return nil
        }
        let lonText = String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), longitude)
        let latText = String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), latitude)
        // 经度在前、纬度在后（彩云官方 URL 约定），小数最多 4 位。
        components.path = "/\(apiVersion)/\(trimmedToken)/\(lonText),\(latText)/\(kind.rawValue).json"
        if kind == .realtime {
            components.queryItems = [URLQueryItem(name: "alert", value: "true")]
        }
        return components.url
    }
}
