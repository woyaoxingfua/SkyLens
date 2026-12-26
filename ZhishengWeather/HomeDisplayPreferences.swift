//
//  HomeDisplayPreferences.swift
//  ZhishengWeather（主 App target）
//
//  主屏显示偏好（App 本地 UserDefaults；不写共享容器）：
//  冷启动默认进入纯净实景 + 二段下拉阈值常量。
//

import CoreGraphics
import Foundation

enum HomeDisplayPreferences {
    /// 冷启动默认进入纯净天气页（默认关）。
    static let coldStartPureKey = "zs.weather.coldStartPure"
    /// 一段：常规下拉刷新阈值（pt）。
    static let refreshPullThreshold: CGFloat = 70
    /// 二段：深拉进入纯净实景阈值（pt）。
    static let deepPullThreshold: CGFloat = 142

    static func distance(_ delta: CGSize) -> CGFloat {
        delta.height > abs(delta.width) ? max(0, delta.height) : 0
    }

    static func stage(_ distance: CGFloat) -> Int {
        distance >= deepPullThreshold ? 2 : (distance >= refreshPullThreshold ? 1 : 0)
    }

    static var coldStartPure: Bool {
        UserDefaults.standard.bool(forKey: coldStartPureKey)
    }

    static func setColdStartPure(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: coldStartPureKey)
    }
}
