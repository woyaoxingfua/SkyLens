//
//  TerrainEngineMode.swift
//  Core / Models  [App + Widget 共用]
//
//  共享地景引擎切换契约：A / B / C 三套地景的档位与本地持久化。
//  此处只提供枚举与偏好存储，具体实现由 App 注册。
//  引擎 A/B/C 分别由后续阶段接入，并共用 AtmosphereVisualState。
//
//  Core 纪律：仅 import Foundation；禁 UIKit / Date() / try! / fatalError。
//
//  store 纪律（对齐 AppearancePreference）：store 是实例依赖，读写必须绑同一实例；
//  本偏好只写 App 本地标准 UserDefaults，不进 App Group 共享容器。
//

import Foundation

/// 三套地景引擎的切换档位（rawValue 即持久化值）。
enum TerrainEngineMode: String, CaseIterable, Codable, Equatable, Sendable {
    /// 引擎 A：真 3D 实景航拍（Phase 2 接入）。
    case a = "A"
    /// 引擎 B：电影级分层美术（Phase 4 接入）。
    case b = "B"
    /// 引擎 C：真实 DEM 3D 物理浮雕（Phase 3 接入）。
    case c = "C"

    /// 缺测 / 非法存储值时的确定性回退档位。
    static let fallback: TerrainEngineMode = .b
}

/// 地景引擎档位持久化（App 本地标准 UserDefaults，不入共享容器）。
struct TerrainEngineModePreference {

    /// 持久化键（App 本地；不放 App Group 共享容器）。
    static let key = "zs.weather.sceneEngine"
    private static let legacyKey = "zs.weather.terrainEngineMode"

    /// 读写共用的存储实例（构造时一次性选定，任何分支都不得绕开）。
    private let defaults: UserDefaults

    /// - Parameter defaults: 读写共用的存储（App 用 `.standard`；
    ///   单测注入 `UserDefaults(suiteName: "zs.test.terrainEngineMode.<UUID>")` 以隔离）。
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.object(forKey: Self.key) == nil,
           let legacy = defaults.string(forKey: Self.legacyKey) {
            defaults.set(Self.normalized(legacy).rawValue, forKey: Self.key)
        }
    }

    /// 归一化：缺失 / 未知值回退 `.fallback`；合法原始值大小写不敏感并去除首尾空白。
    static func normalized(_ raw: String?) -> TerrainEngineMode {
        guard let raw else { return .fallback }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return TerrainEngineMode(rawValue: value) ?? .fallback
    }

    /// 当前档位（读本实例绑定的 store；缺失或非法 → `.fallback`）。
    func mode() -> TerrainEngineMode {
        Self.normalized(defaults.string(forKey: Self.key))
    }

    /// 写入档位（写本实例绑定的 store；规范化存储为 "A" / "B" / "C"）。
    func setMode(_ mode: TerrainEngineMode) {
        defaults.set(mode.rawValue, forKey: Self.key)
    }
}
