//
//  ContentView.swift
//  ZhishengWeather（主 App target）
//
//  薄入口：兼容既有 RootView / 测试引用；主屏职责已拆分为
//  `HomeContainerView`（容器/手势/路由）、`PureWeatherSceneView`（纯净实景）、
//  `WeatherDetailFeedView`（常规数据流与 HomeSectionOrder 排序）。
//

import SwiftUI

@MainActor
struct ContentView: View {

    let viewModel: WeatherViewModel
    let appearance: AppearanceStore
    let activityManager: WeatherActivityManager

    var body: some View {
        HomeContainerView(viewModel: viewModel,
                          appearance: appearance,
                          activityManager: activityManager)
    }
}
