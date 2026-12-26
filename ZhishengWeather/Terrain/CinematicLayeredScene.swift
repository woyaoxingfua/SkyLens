//
//  CinematicLayeredScene.swift
//  ZhishengWeather / Terrain
//
//  Phase 4 引擎 B：电影级分层美术。
//  单 Pass 全屏 GPU 渲染天穹、云海、4 层空气透视山峦、谷雾与实时天光水面倒影，
//  彻底消除天地拼接缝、地图水印与路名杂字。
//

import SwiftUI

struct CinematicLayeredScene: View, TerrainSceneRendering {
    static let mode = TerrainEngineMode.b

    let site: TerrainSite
    let state: AtmosphereVisualState
    let style: TerrainMapStyle

    var body: some View {
        var unified = state
        unified.terrainBlendStart = site.terrainType == .urbanPlain ? -1 : 0
        return AtmosphereRendererView(state: unified)
            .ignoresSafeArea()
    }
}
