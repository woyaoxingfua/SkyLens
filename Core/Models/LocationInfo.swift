//
//  LocationInfo.swift
//  Core / Models  [App + Widget 共用]
//
//  城市名 + 经纬度 + 是否为回落（fallback）坐标。
//

import Foundation

/// 查询天气所使用的地理位置。
struct LocationInfo: Codable, Equatable, Sendable {

    /// 展示用城市名（例如「北京」或「当前位置」）。
    var name: String
    /// 纬度（WGS84）。
    var latitude: Double
    /// 经度（WGS84）。
    var longitude: Double
    /// 是否为回落的默认坐标（授权被拒 / 失败 / 超时）。
    var isFallback: Bool

    // ── 反地理编码行政区划（全部追加在末尾、可选、默认 nil）────────────────
    // 旧缓存 JSON 缺这些键 → 合成 Codable 解码为 nil，不抛错（禁止手写 init(from:)）。
    /// 国家/地区（如“中国”）。供 RegionalSourcePolicy 精确判国内/海外。
    var country: String? = nil
    /// 省 / 直辖市（如“广东省”“北京市”）。
    var administrativeArea: String? = nil
    /// 地级市 / 直辖市（如“深圳市”“北京市”）。
    var locality: String? = nil
    /// 区 / 县（如“南山区”“朝阳区”）。
    var subLocality: String? = nil
    /// 街道 / 镇 / 道路（如“粤海街道”）。
    var street: String? = nil

    init(name: String,
         latitude: Double,
         longitude: Double,
         isFallback: Bool,
         country: String? = nil,
         administrativeArea: String? = nil,
         locality: String? = nil,
         subLocality: String? = nil,
         street: String? = nil) {
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.isFallback = isFallback
        self.country = country
        self.administrativeArea = administrativeArea
        self.locality = locality
        self.subLocality = subLocality
        self.street = street
    }

    /// 默认回落坐标：北京。
    static let beijing = LocationInfo(
        name: "北京",
        latitude: 39.9042,
        longitude: 116.4074,
        isFallback: true
    )

    // MARK: - 展示拼装（纯计算，不参与 Codable 存储）

    /// 主标题：优先「市 · 区」；直辖市去重为「北京 · 朝阳区」；缺省退回 name。
    ///
    /// 缺测不编造：任何地址分量缺失时只用已有分量，全部缺失回退 `name`
    /// （反地理编码失败时即「当前位置」）。
    var displayCityTitle: String {
        let city = Self.cityName(locality: locality,
                                 administrativeArea: administrativeArea,
                                 fallback: name)
        guard let district = Self.cleaned(subLocality), district != city else {
            return city
        }
        return "\(city) · \(district)"
    }

    /// 副标题：仅当地址解析出街道时返回街道名；否则 nil（UI 隐藏该行）。
    var displayStreetSubtitle: String? {
        StreetDisplayFormatter.conciseStreet(street)
    }

    /// 去空白后的可选串；空串视作缺失。
    private static func cleaned(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 四个直辖市的常见写法（带/不带“市”后缀）。
    private static let municipalities: Set<String> = [
        "北京", "北京市", "上海", "上海市", "天津", "天津市", "重庆", "重庆市"
    ]

    /// 城市展示名：普通地级市保留 locality 原文（如「深圳市」）；
    /// 直辖市统一去掉“市”后缀（如「北京」），避免与 subLocality 拼装时重复。
    /// locality 缺失时，若是直辖市则用 administrativeArea，否则回退 name。
    private static func cityName(locality: String?,
                                 administrativeArea: String?,
                                 fallback: String) -> String {
        if let locality = cleaned(locality) {
            if municipalities.contains(locality) {
                return locality.hasSuffix("市") ? String(locality.dropLast()) : locality
            }
            return locality
        }
        if let admin = cleaned(administrativeArea), municipalities.contains(admin) {
            return admin.hasSuffix("市") ? String(admin.dropLast()) : admin
        }
        if let admin = cleaned(administrativeArea) {
            return admin
        }
        return cleaned(fallback) ?? fallback
    }
}
