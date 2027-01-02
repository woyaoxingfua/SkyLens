//
//  DEMRelief3DScene.swift
//  ZhishengWeather / Terrain
//
//  Phase 3 引擎 C：SwiftUI ↔ MTKView 封装。
//  首帧使用确定性 fallbackGrid 立即渲染；后台异步拉取真实 9×9 DEM 高程网格后热更新 GPU 缓冲。
//

import CoreGraphics
import MetalKit
import SwiftUI
import UIKit

/// 监听 window 可见性以配合省电闸门暂停渲染。
final class DEMReliefMTKView: WeatherRenderSurface {
    var onWindowVisibilityChange: ((Bool) -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowVisibilityChange?(window != nil)
    }
}

enum TerrainOrigin: String {
    case loading = "地形加载中"
    case measured = "高程网格"
    case fallback = "示意地形"
}

struct DEMRelief3DScene: UIViewRepresentable {
    static let mode = TerrainEngineMode.c

    let site: TerrainSite
    let state: AtmosphereVisualState
    let style: TerrainMapStyle
    var origin: Binding<TerrainOrigin>

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.homeRenderPolicy) private var homePolicy
    @AppStorage("zs.weather.stillScene") private var stillScene = false

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> DEMReliefMTKView {
        let mtkView = DEMReliefMTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.depthStencilPixelFormat = .depth32Float
        mtkView.homeSurface = homePolicy != nil
        mtkView.configureBudget()
        mtkView.isOpaque = false
        mtkView.backgroundColor = .clear
        mtkView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        mtkView.isMultipleTouchEnabled = false
        mtkView.isUserInteractionEnabled = false

        if let device = mtkView.device {
            let renderer = DEMReliefMetalRenderer(device: device,
                                                  site: site,
                                                  state: state,
                                                  style: style)
            mtkView.delegate = renderer
            context.coordinator.renderer = renderer
        }

        context.coordinator.origin = origin
        context.coordinator.animated = state.thunderstorm && !reduceMotion && !stillScene && homePolicy?.constrained != true
        context.coordinator.attach(view: mtkView)
        context.coordinator.setSceneActive(scenePhase == .active && homePolicy?.scrolling != true)
        mtkView.onWindowVisibilityChange = { [weak coordinator = context.coordinator] visible in
            coordinator?.setWindowVisible(visible)
        }
        context.coordinator.loadDEMIfNeeded(for: site)
        return mtkView
    }

    func updateUIView(_ uiView: DEMReliefMTKView, context: Context) {
        let changed = context.coordinator.renderer?.update(site: site, state: state, style: style) == true
        context.coordinator.origin = origin
        context.coordinator.animated = state.thunderstorm && !reduceMotion && !stillScene && homePolicy?.constrained != true
        if changed { context.coordinator.invalidate() }
        context.coordinator.setSceneActive(scenePhase == .active && homePolicy?.scrolling != true)
        context.coordinator.loadDEMIfNeeded(for: site)
    }

    static func dismantleUIView(_ uiView: DEMReliefMTKView, coordinator: Coordinator) {
        coordinator.teardown()
        uiView.onWindowVisibilityChange = nil
        uiView.delegate = nil
        uiView.isPaused = true
    }

    @MainActor
    final class Coordinator: NSObject {
        weak var view: DEMReliefMTKView?
        var origin: Binding<TerrainOrigin>?
        var renderer: DEMReliefMetalRenderer?

        var animated = false
        private var rendering = false
        private var continuous = false
        private var sceneIsActive = true
        private var appIsActive = true
        private var windowIsVisible = false
        private var observers: [NSObjectProtocol] = []
        private var loadedSite: TerrainSite?
        private var lastFailureSite: TerrainSite?
        private var lastFailureAt: Date?
        private static let retryCooldown: TimeInterval = 15
        private var fetchTask: Task<Void, Never>?

        func attach(view: DEMReliefMTKView) {
            self.view = view
            windowIsVisible = view.window != nil
            let center = NotificationCenter.default
            observers.append(center.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.appIsActive = false
                    self?.applyGate()
                }
            })
            observers.append(center.addObserver(
                forName: UIApplication.willEnterForegroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.appIsActive = true
                    self?.applyGate()
                }
            })
            applyGate()
        }

        func setSceneActive(_ active: Bool) {
            sceneIsActive = active
            applyGate()
        }

        func setWindowVisible(_ visible: Bool) {
            windowIsVisible = visible
            applyGate()
        }

        func applyGate() {
            let shouldRender = AtmosphereRenderGate.shouldRender(
                isVisible: windowIsVisible,
                sceneIsActive: sceneIsActive,
                appIsActive: appIsActive
            )
            let running = shouldRender && animated
            guard rendering != shouldRender || continuous != running || view?.enableSetNeedsDisplay != !running else { return }
            rendering = shouldRender
            continuous = running
            renderer?.isActive = rendering
            view?.isPaused = !continuous
            view?.enableSetNeedsDisplay = !continuous
            invalidate()
        }

        // 地形没有逐帧动画时，仅相机、光照、网格和尺寸变化需要重绘。
        func invalidate() {
            if rendering && !continuous { view?.setNeedsDisplay() }
        }

        func loadDEMIfNeeded(for site: TerrainSite) {
            if let previous = loadedSite, !Self.significantlyDifferent(previous, site) {
                return
            }
            // 同一地点加载失败后保留短暂退避，避免离线时被 SwiftUI 频繁重刷触发网络风暴；
            // 超过退避期或切换地点后会重新尝试拉取。
            if let failed = lastFailureSite,
               let failedAt = lastFailureAt,
               !Self.significantlyDifferent(failed, site),
               Date().timeIntervalSince(failedAt) < Self.retryCooldown {
                return
            }
            loadedSite = site

            fetchTask?.cancel()
            fetchTask = Task { [weak self] in
                guard !Task.isCancelled else { return }
                let now = Date()
                // 优先探测内存/磁盘缓存：命中则直接构建实测网格并跳过 fallbackGrid 上传，消除山体弹跳。
                if let cachedHiRes = await TerrariumElevationLoader.shared.fetchCachedIfAvailable(
                    latitude: site.latitude,
                    longitude: site.longitude,
                    spanKilometers: ElevationGridService.defaultSpanKilometers,
                    size: 65,
                    now: now
                ) {
                    guard !Task.isCancelled else { return }
                    let mesh = await Task.detached(priority: .userInitiated) {
                        DEMTerrainMeshBuilder.buildMesh(from: cachedHiRes, resolution: 65)
                    }.value
                    guard !Task.isCancelled else { return }
                    self?.lastFailureSite = nil
                    self?.lastFailureAt = nil
                    self?.origin?.wrappedValue = .measured
                    self?.renderer?.updateMesh(mesh)
                    self?.invalidate()
                    return
                }

                guard !Task.isCancelled else { return }
                self?.origin?.wrappedValue = .loading
                let fallback = await Task.detached(priority: .userInitiated) {
                    let grid = ElevationGridService.fallbackGrid(
                        latitude: site.latitude, longitude: site.longitude,
                        elevation: site.elevation, relief: site.relief, bearing: site.bearing)
                    return DEMTerrainMeshBuilder.buildMesh(from: grid, resolution: 65)
                }.value
                guard !Task.isCancelled else { return }
                self?.renderer?.updateMesh(fallback)
                self?.invalidate()
                do {
                    let grid: ElevationGrid
                    if let hiRes = try? await TerrariumElevationLoader.shared.fetch(
                        latitude: site.latitude,
                        longitude: site.longitude,
                        spanKilometers: ElevationGridService.defaultSpanKilometers,
                        size: 65,
                        now: now
                    ) {
                        grid = hiRes
                    } else {
                        grid = try await ElevationGridService.shared.fetch(
                            latitude: site.latitude,
                            longitude: site.longitude,
                            spanKilometers: ElevationGridService.defaultSpanKilometers,
                            now: now
                        )
                    }
                    guard !Task.isCancelled else { return }
                    let mesh = await Task.detached(priority: .userInitiated) {
                        DEMTerrainMeshBuilder.buildMesh(from: grid, resolution: 65)
                    }.value
                    guard !Task.isCancelled else { return }
                    self?.lastFailureSite = nil
                    self?.lastFailureAt = nil
                    self?.origin?.wrappedValue = .measured
                    self?.renderer?.updateMesh(mesh)
                    self?.invalidate()
                } catch {
                    guard !Task.isCancelled else { return }
                    // 失败时清空 loadedSite 并记录退避时间，确保后续可重试而不是永久锁死。
                    if let currentLoaded = self?.loadedSite, !Self.significantlyDifferent(currentLoaded, site) {
                        self?.loadedSite = nil
                    }
                    self?.lastFailureSite = site
                    self?.lastFailureAt = Date()
                    self?.origin?.wrappedValue = .fallback
                }
            }
        }

        private static func significantlyDifferent(_ lhs: TerrainSite, _ rhs: TerrainSite) -> Bool {
            lhs.latitude != rhs.latitude
                || lhs.longitude != rhs.longitude
                || Swift.abs(lhs.relief - rhs.relief) > 1.0
                || Swift.abs(lhs.elevation - rhs.elevation) > 1.0
                || Swift.abs(lhs.bearing - rhs.bearing) > 1.0
        }

        func teardown() {
            fetchTask?.cancel()
            fetchTask = nil
            origin = nil
            let center = NotificationCenter.default
            for observer in observers {
                center.removeObserver(observer)
            }
            observers.removeAll()
            renderer?.isActive = false
        }
    }
}

/// 免费公开高精度 Terrarium PNG 高程瓦片加载器（30m 级），仅在主 App 层使用。
/// 解码公式：elevation = (R * 256.0 + G + B / 256.0) - 32768.0。
/// 失败或离线时由调用方无缝回退到 Open-Meteo 9×9 `ElevationGridService`。
actor TerrariumElevationLoader {
    static let shared = TerrariumElevationLoader()

    private struct DecodedTile: Sendable {
        let width: Int
        let height: Int
        let bytes: [UInt8]
        let fetchedAt: Date
    }

    private struct TileCoord: Sendable, Hashable {
        let x: Int
        let y: Int
        let key: String
    }

    private struct TileBounds: Sendable {
        let northLat: Double
        let southLat: Double
        let westLon: Double
        let eastLon: Double
        let coords: [TileCoord]
    }

    private enum LoaderError: Error { case invalidCoordinate, invalidTile, unavailable }

    private static let zoom = 11
    private static let maxMemoryCacheEntries = 32
    private static let cacheTTL: TimeInterval = 30 * 24 * 3600
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 12
        config.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: config)
    }()

    private var memoryCache: [String: DecodedTile] = [:]
    private var memoryCacheOrder: [String] = []
    private let cacheDir: URL? = {
        let fm = FileManager.default
        guard let base = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("TerrariumDEM/v1", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// 仅探测内存与磁盘缓存（不发起网络请求），用于跳过 fallbackGrid 上传。
    func fetchCachedIfAvailable(latitude: Double,
                                longitude: Double,
                                spanKilometers: Double,
                                size: Int,
                                now: Date) -> ElevationGrid? {
        guard let bounds = Self.computeTileBounds(latitude: latitude,
                                                  longitude: longitude,
                                                  spanKilometers: spanKilometers) else {
            return nil
        }
        var tiles: [String: DecodedTile] = [:]
        tiles.reserveCapacity(bounds.coords.count)
        for coord in bounds.coords {
            guard let tile = loadCachedTile(key: coord.key, now: now) else { return nil }
            tiles[coord.key] = tile
        }
        return try? Self.assembleGrid(tiles: tiles,
                                      bounds: bounds,
                                      latitude: latitude,
                                      longitude: longitude,
                                      spanKilometers: spanKilometers,
                                      size: size,
                                      now: now)
    }

    func fetch(latitude: Double,
               longitude: Double,
               spanKilometers: Double,
               size: Int,
               now: Date) async throws -> ElevationGrid {
        guard let bounds = Self.computeTileBounds(latitude: latitude,
                                                  longitude: longitude,
                                                  spanKilometers: spanKilometers) else {
            throw LoaderError.invalidCoordinate
        }
        let z = Self.zoom

        // 并发拉取所有所需瓦片（跨 ±180° 经线已在 computeTileBounds 中按模 1<<z 展开去重）。
        var tiles: [String: DecodedTile] = [:]
        tiles.reserveCapacity(bounds.coords.count)
        try await withThrowingTaskGroup(of: (String, DecodedTile).self) { group in
            for coord in bounds.coords {
                group.addTask {
                    let tile = try await self.loadTile(z: z, x: coord.x, y: coord.y, key: coord.key, now: now)
                    return (coord.key, tile)
                }
            }
            for try await (key, tile) in group {
                tiles[key] = tile
            }
        }

        return try Self.assembleGrid(tiles: tiles,
                                     bounds: bounds,
                                     latitude: latitude,
                                     longitude: longitude,
                                     spanKilometers: spanKilometers,
                                     size: size,
                                     now: now)
    }

    private nonisolated static func unwrappedTileX(_ lon: Double, tileCount: Double) -> Double {
        (lon + 180.0) / 360.0 * tileCount
    }

    private nonisolated static func tileY(_ lat: Double, tileCount: Double) -> Double {
        let rad = Swift.max(-85.0, Swift.min(85.0, lat)) * .pi / 180.0
        return (1.0 - asinh(tan(rad)) / .pi) * 0.5 * tileCount
    }

    private nonisolated static func computeTileBounds(latitude: Double,
                                                      longitude: Double,
                                                      spanKilometers: Double) -> TileBounds? {
        guard latitude.isFinite, longitude.isFinite,
              (-85.0...85.0).contains(latitude),
              (-180.0...180.0).contains(longitude),
              spanKilometers.isFinite, spanKilometers > 0 else {
            return nil
        }
        let z = Self.zoom
        let tileCountInt = 1 << z
        let tileCount = Double(tileCountInt)
        let latHalfDeg = (spanKilometers * 0.5) / 111.32
        let cosLat = Swift.max(0.1, cos(latitude * .pi / 180.0))
        let lonHalfDeg = (spanKilometers * 0.5) / (111.32 * cosLat)

        let northLat = Swift.min(85.0, latitude + latHalfDeg)
        let southLat = Swift.max(-85.0, latitude - latHalfDeg)
        let westLon = longitude - lonHalfDeg
        let eastLon = longitude + lonHalfDeg

        let maxIdx = tileCountInt - 1
        // 使用未取模的连续瓦片列号计算跨度，正确处理 ±180° 日界线两侧瓦片。
        let rawMinTX = Int(floor(unwrappedTileX(westLon, tileCount: tileCount)))
        let rawMaxTX = Int(floor(unwrappedTileX(eastLon, tileCount: tileCount)))
        let minTY = Swift.max(0, Swift.min(maxIdx, Int(floor(tileY(northLat, tileCount: tileCount)))))
        let maxTY = Swift.max(0, Swift.min(maxIdx, Int(floor(tileY(southLat, tileCount: tileCount)))))

        // 防御异常跨度导致过多瓦片请求。
        guard (rawMaxTX - rawMinTX) >= 0, (rawMaxTX - rawMinTX) <= 2,
              (maxTY - minTY) >= 0, (maxTY - minTY) <= 2 else {
            return nil
        }

        var coords: [TileCoord] = []
        var seen = Set<String>()
        for ty in minTY...maxTY {
            for tx in rawMinTX...rawMaxTX {
                let wx = ((tx % tileCountInt) + tileCountInt) % tileCountInt
                let key = "\(z)_\(wx)_\(ty)"
                if seen.insert(key).inserted {
                    coords.append(TileCoord(x: wx, y: ty, key: key))
                }
            }
        }
        return TileBounds(northLat: northLat,
                          southLat: southLat,
                          westLon: westLon,
                          eastLon: eastLon,
                          coords: coords)
    }

    private nonisolated static func assembleGrid(tiles: [String: DecodedTile],
                                                 bounds: TileBounds,
                                                 latitude: Double,
                                                 longitude: Double,
                                                 spanKilometers: Double,
                                                 size: Int,
                                                 now: Date) throws -> ElevationGrid {
        let safeSize = Swift.max(2, Swift.min(129, size))
        let z = Self.zoom
        let tileCountInt = 1 << z
        let tileCount = Double(tileCountInt)
        let maxIdx = tileCountInt - 1

        var elevations: [Double] = []
        elevations.reserveCapacity(safeSize * safeSize)
        var minElev = Double.greatestFiniteMagnitude
        var maxElev = -Double.greatestFiniteMagnitude
        let denom = Double(safeSize - 1)

        for row in 0..<safeSize {
            let v = Double(row) / denom
            let sampleLat = bounds.northLat + (bounds.southLat - bounds.northLat) * v
            let gy = tileY(sampleLat, tileCount: tileCount)
            let ty = Swift.max(0, Swift.min(maxIdx, Int(floor(gy))))
            let fy = Swift.max(0.0, Swift.min(1.0, gy - Double(ty)))
            for col in 0..<safeSize {
                let u = Double(col) / denom
                let sampleLon = bounds.westLon + (bounds.eastLon - bounds.westLon) * u
                let gx = unwrappedTileX(sampleLon, tileCount: tileCount)
                let tx = Int(floor(gx))
                let wx = ((tx % tileCountInt) + tileCountInt) % tileCountInt
                let fx = Swift.max(0.0, Swift.min(1.0, gx - Double(tx)))
                guard let tile = tiles["\(z)_\(wx)_\(ty)"] else {
                    throw LoaderError.unavailable
                }
                let elev = Self.sampleElevation(tile: tile, u: fx, v: fy)
                guard elev.isFinite else { throw LoaderError.invalidTile }
                elevations.append(elev)
                if elev < minElev { minElev = elev }
                if elev > maxElev { maxElev = elev }
            }
        }

        guard elevations.count == safeSize * safeSize, minElev.isFinite, maxElev.isFinite else {
            throw LoaderError.invalidTile
        }
        return ElevationGrid(
            rows: safeSize,
            columns: safeSize,
            centerLatitude: latitude,
            centerLongitude: longitude,
            spanKilometers: spanKilometers,
            elevations: elevations,
            minElevation: minElev,
            maxElevation: Swift.max(minElev, maxElev),
            sampledAt: now
        )
    }

    private func touchMemoryCache(key: String) {
        if let idx = memoryCacheOrder.firstIndex(of: key) {
            memoryCacheOrder.remove(at: idx)
        }
        memoryCacheOrder.append(key)
    }

    private func storeInMemoryCache(key: String, tile: DecodedTile) {
        memoryCache[key] = tile
        touchMemoryCache(key: key)
        // LRU 淘汰，限制最多缓存 32 张瓦片，避免长会话内存持续增长。
        while memoryCacheOrder.count > Self.maxMemoryCacheEntries {
            let evicted = memoryCacheOrder.removeFirst()
            memoryCache.removeValue(forKey: evicted)
        }
    }

    private func loadCachedTile(key: String, now: Date) -> DecodedTile? {
        if let cached = memoryCache[key] {
            if now.timeIntervalSince(cached.fetchedAt) < Self.cacheTTL {
                touchMemoryCache(key: key)
                return cached
            }
            memoryCache.removeValue(forKey: key)
            if let idx = memoryCacheOrder.firstIndex(of: key) {
                memoryCacheOrder.remove(at: idx)
            }
        }
        if let fileURL = cacheDir?.appendingPathComponent("\(key).png"),
           let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
           let modDate = attrs[.modificationDate] as? Date,
           now.timeIntervalSince(modDate) < Self.cacheTTL,
           let data = try? Data(contentsOf: fileURL),
           let tile = Self.decodePNG(data: data, fetchedAt: modDate) {
            storeInMemoryCache(key: key, tile: tile)
            return tile
        }
        return nil
    }

    private func loadTile(z: Int, x: Int, y: Int, key: String, now: Date) async throws -> DecodedTile {
        if let cached = loadCachedTile(key: key, now: now) {
            return cached
        }
        guard let url = URL(string: "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/\(z)/\(x)/\(y).png") else {
            throw LoaderError.invalidTile
        }
        let (data, response) = try await Self.session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              data.count > 128, data.count <= 2_500_000,
              let tile = Self.decodePNG(data: data, fetchedAt: now) else {
            throw LoaderError.unavailable
        }
        if let fileURL = cacheDir?.appendingPathComponent("\(key).png") {
            try? data.write(to: fileURL, options: .atomic)
        }
        storeInMemoryCache(key: key, tile: tile)
        return tile
    }

    private nonisolated static func decodePNG(data: Data, fetchedAt: Date) -> DecodedTile? {
        guard let uiImage = UIImage(data: data), let cgImage = uiImage.cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        guard width >= 64, height >= 64, width <= 512, height <= 512 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let drawn = bytes.withUnsafeMutableBytes { ptr -> Bool in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(data: base,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: width * 4,
                                      space: colorSpace,
                                      bitmapInfo: bitmapInfo) else { return false }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        return DecodedTile(width: width, height: height, bytes: bytes, fetchedAt: fetchedAt)
    }

    private nonisolated static func sampleElevation(tile: DecodedTile, u: Double, v: Double) -> Double {
        let fx = Swift.max(0.0, Swift.min(1.0, u)) * Double(tile.width - 1)
        let fy = Swift.max(0.0, Swift.min(1.0, v)) * Double(tile.height - 1)
        let x0 = Int(floor(fx))
        let y0 = Int(floor(fy))
        let x1 = Swift.min(tile.width - 1, x0 + 1)
        let y1 = Swift.min(tile.height - 1, y0 + 1)
        let tx = fx - Double(x0)
        let ty = fy - Double(y0)

        func elevAt(_ x: Int, _ y: Int) -> Double {
            let idx = (y * tile.width + x) * 4
            let r = Double(tile.bytes[idx])
            let g = Double(tile.bytes[idx + 1])
            let b = Double(tile.bytes[idx + 2])
            return (r * 256.0 + g + b / 256.0) - 32768.0
        }

        let top = elevAt(x0, y0) + (elevAt(x1, y0) - elevAt(x0, y0)) * tx
        let bottom = elevAt(x0, y1) + (elevAt(x1, y1) - elevAt(x0, y1)) * tx
        return top + (bottom - top) * ty
    }
}
