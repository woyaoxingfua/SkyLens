//
//  RootView.swift
//  ZhishengWeather（主 App target）
//
//  根视图：把「外观档位 + 系统深浅」经纯函数解析为配色，
//  以 `.environment(\.weatherTheme, palette)` 环境值传播（同时兼容写
//  `Theme.activePalette` 供旧 token 读取）。**不再使用 `.id()` 强拆整棵树**
//  → 深浅色切换不重置导航/滚动/手势/纯景时间轴，也不打断动画。
//

import SwiftUI

/// App 根视图。
@MainActor
struct RootView: View {

    /// 视图模型（App 级单例）。
    let viewModel: WeatherViewModel

    /// 外观存储（App 级单例）。
    let appearance: AppearanceStore

    /// 实时活动管理器（与 VM 同一实例，透传给 ContentView → 设置页）。
    let activityManager: WeatherActivityManager

    /// 系统深浅（仅在「跟随系统」档位下参与解析）。
    @Environment(\.colorScheme) private var systemScheme

    /// 当前应生效的配色标识（纯函数解析，分支不在 body 内散落）。
    private var paletteID: ThemePaletteID {
        ThemePalette.resolve(appearance: appearance.setting, systemScheme: systemScheme)
    }

    /// 需要向系统声明的深浅偏好（「跟随系统」时为 nil = 不覆盖）。
    private var preferredScheme: ColorScheme? {
        switch appearance.setting {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }

    var body: some View {
        let id = paletteID
        let palette = ThemePalette.palette(for: id)
        let _ = Theme.activePalette = palette
        ContentView(viewModel: viewModel, appearance: appearance, activityManager: activityManager)
            .weatherTheme(palette)
            .tint(palette.accent)
            .preferredColorScheme(preferredScheme)
    }
}
