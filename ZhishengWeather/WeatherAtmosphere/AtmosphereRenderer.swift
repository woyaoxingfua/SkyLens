//
//  AtmosphereRenderer.swift
//  ZhishengWeather（主 App target）
//
//  Phase 1 共享大气引擎的 Metal 渲染器。
//  Pass 1：将程序化天穹/日月/体积云/雨雪渲染到离屏纹理；
//  Pass 2：以离屏纹理为背景，叠加带折射的玻璃水珠（不读取当前 drawable，避免反馈环）。
//

import MetalKit
import QuartzCore
import simd

/// 与 AtmosphereShaders.metal 完全同布局的 uniform（9 × float4 = 144 bytes）。
struct AtmosphereUniforms {
    var viewportTime: SIMD4<Float> = .zero  // width, height, time, frame
    var sun: SIMD4<Float> = .zero           // altDeg, azDeg, 0, elevationNorm
    var moon: SIMD4<Float> = .zero          // altDeg, azDeg, phaseRad, illumination
    var weather: SIMD4<Float> = .zero       // cloud, rain, snow, thunderstorm
    var wind: SIMD4<Float> = .zero          // speed, dirRad, visibilityMeters, aqi
    var motion: SIMD4<Float> = .zero        // roll, pitch, isDay, lightningFlash
    var ridge0: SIMD4<Float> = .zero
    var ridge1: SIMD4<Float> = .zero
    var ridge2: SIMD4<Float> = .zero
}

/// 管线可跨视图重用，纹理、uniform 和命令缓冲仍由每个视图单独持有。
final class WeatherPipelineCache {
    private let lock = NSLock()
    private var store: [String: MTLRenderPipelineState] = [:]

    func pipeline(_ device: MTLDevice, key: String,
                  create: () -> MTLRenderPipelineState?) -> MTLRenderPipelineState? {
        lock.lock()
        defer { lock.unlock() }
        if let program = store[key], program.device === device { return program }
        guard let program = create() else { return nil }
        store[key] = program
        return program
    }
}

final class AtmosphereRenderer: NSObject, MTKViewDelegate {

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue?
    private let atmospherePipeline: MTLRenderPipelineState?
    private let surfacePipeline: MTLRenderPipelineState?
    private let linearSampler: MTLSamplerState?

    private var sceneTexture: MTLTexture?
    private var sceneTextureSize: CGSize = .zero
    /// 复用的离屏 Pass 描述符，避免每帧构造新对象。
    private let scenePass: MTLRenderPassDescriptor = {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        return pass
    }()
    private var state: AtmosphereVisualState
    private var startTime: CFTimeInterval = CACurrentMediaTime()
    private var frameIndex: Float = 0
    private var prepared: AtmosphereUniforms?
    private let inFlight = DispatchSemaphore(value: 2)
    private static let programs = WeatherPipelineCache()

    /// 只有可见 + 前台才为 true；MTKView 在 Coordinator 中同步暂停。
    var isActive: Bool = true

    init(device: MTLDevice, state: AtmosphereVisualState) {
        self.device = device
        self.state = state
        self.commandQueue = device.makeCommandQueue()
        self.atmospherePipeline = Self.programs.pipeline(device, key: "atmosphere") {
            Self.makePipeline(device: device, fragment: "atmosphereFragment")
        }
        self.surfacePipeline = Self.programs.pipeline(device, key: "surface") {
            Self.makePipeline(device: device, fragment: "surfaceFragment")
        }

        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.mipFilter = .notMipmapped
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        self.linearSampler = device.makeSamplerState(descriptor: samplerDescriptor)
        super.init()
    }

    func update(state: AtmosphereVisualState) -> Bool {
        guard state != self.state else { return false }
        self.state = state
        prepared = nil
        return true
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        sceneTexture = nil
        scenePass.colorAttachments[0].texture = nil
        sceneTextureSize = .zero
    }

    func draw(in view: MTKView) {
        // 丢弃 GPU 排队中的冗余帧，防止主线程等待可用 drawable。
        guard isActive, inFlight.wait(timeout: .now()) == .success else { return }
        var submitted = false
        defer { if !submitted { inFlight.signal() } }
        guard let commandQueue,
              let atmospherePipeline,
              let surfacePipeline,
              let drawable = view.currentDrawable,
              let renderPass = view.currentRenderPassDescriptor else { return }
        let size = view.drawableSize
        guard size.width >= 1, size.height >= 1 else { return }

        // 无玻璃折射、无地形合成时，直接绘入屏幕，省掉全屏写入和二次采样。
        // 雨强阈值与 surfaceFragment 真正绘制边缘水珠的 wet > 0.35 对齐，避免 0.04..0.35 空跑 Pass 2。
        let direct = state.terrainBlendStart <= 0 && state.rainIntensity <= 0.35 && !state.thunderstorm
        if !direct, sceneTexture == nil || sceneTextureSize != size {
            sceneTexture = makeSceneTexture(size: size)
            sceneTextureSize = size
        }
        guard direct || sceneTexture != nil else { return }

        let elapsed = view.enableSetNeedsDisplay ? 0 : Float(CACurrentMediaTime() - startTime)
        frameIndex += 1
        if prepared == nil {
            prepared = Self.uniforms(state: state, size: size, elapsed: elapsed, frame: frameIndex)
        }
        guard var uniforms = prepared else { return }
        uniforms.viewportTime = SIMD4(Float(size.width), Float(size.height), elapsed, frameIndex)

        guard let commandBuffer = commandQueue.makeCommandBuffer() else { return }

        // Pass 1：大气 → 离屏纹理（仅在需要 Pass 2 时绑定并复用缓存的 Pass 描述符）
        if !direct {
            scenePass.colorAttachments[0].texture = sceneTexture
        } else {
            scenePass.colorAttachments[0].texture = nil
        }
        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: direct ? renderPass : scenePass) {
            var uniformsCopy = uniforms
            encoder.setRenderPipelineState(atmospherePipeline)
            encoder.setFragmentBytes(&uniformsCopy,
                                     length: MemoryLayout<AtmosphereUniforms>.stride,
                                     index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }

        // Pass 2：玻璃水珠折射（采样 Pass 1）
        if !direct, let drawableEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPass) {
            var uniformsCopy = uniforms
            drawableEncoder.setRenderPipelineState(surfacePipeline)
            drawableEncoder.setFragmentBytes(&uniformsCopy,
                                             length: MemoryLayout<AtmosphereUniforms>.stride,
                                             index: 0)
            drawableEncoder.setFragmentTexture(sceneTexture, index: 0)
            if let linearSampler {
                drawableEncoder.setFragmentSamplerState(linearSampler, index: 0)
            }
            drawableEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            drawableEncoder.endEncoding()
        }

        commandBuffer.addCompletedHandler { [inFlight] _ in inFlight.signal() }
        submitted = true
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private func makeSceneTexture(size: CGSize) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                                  width: Int(size.width),
                                                                  height: Int(size.height),
                                                                  mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        return device.makeTexture(descriptor: descriptor)
    }

    private static func makePipeline(device: MTLDevice,
                                     fragment: String) -> MTLRenderPipelineState? {
        guard let library = device.makeDefaultLibrary() else {
            print("[Atmosphere] 无法加载默认 Metal 库")
            return nil
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "atmosphereVertex")
        descriptor.fragmentFunction = library.makeFunction(name: fragment)
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        do {
            return try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            print("[Atmosphere] 创建管线失败（\(fragment)）：\(error)")
            return nil
        }
    }

    private static func uniforms(state: AtmosphereVisualState,
                                 size: CGSize,
                                 elapsed: Float,
                                 frame: Float) -> AtmosphereUniforms {
        var ridge = Array(state.horizonRidge.prefix(12))
        while ridge.count < 12 { ridge.append(0.08) }
        let ridgeFloats = ridge.map { Float(min(max($0, 0), 1)) }
        let elevation = Float(min(max((state.elevationMeters ?? 0) / 4000, 0), 1))
        let visibility = Float(state.visibilityMeters ?? 22000)
        let aqi = Float(state.aqi ?? 0)
        let flash = state.lightningFlash > 0
            ? Float(state.lightningFlash)
            : 0
        return AtmosphereUniforms(
            viewportTime: SIMD4<Float>(Float(size.width), Float(size.height), elapsed, frame),
            sun: SIMD4<Float>(Float(state.solarAltitudeDegrees),
                              Float(state.solarAzimuthDegrees),
                              Float(state.terrainBlendStart),
                              elevation),
            moon: SIMD4<Float>(Float(state.moonAltitudeDegrees),
                               Float(state.moonAzimuthDegrees),
                               Float(state.moonPhaseAngle),
                               Float(state.moonIllumination)),
            weather: SIMD4<Float>(Float(state.cloudCover),
                                  Float(state.rainIntensity),
                                  Float(state.snowIntensity),
                                  state.thunderstorm ? 1 : 0),
            wind: SIMD4<Float>(Float(state.windSpeed),
                               Float(state.windDirectionDegrees * .pi / 180),
                               visibility,
                               aqi),
            motion: SIMD4<Float>(Float(state.roll + state.cameraYawOffsetDegrees / 42.0),
                                 Float(max(-1.2, min(1.2, state.pitch + state.cameraPitchOffsetDegrees / 15.0))),
                                 state.isDay ? 1 : 0,
                                 flash),
            ridge0: SIMD4<Float>(ridgeFloats[0], ridgeFloats[1], ridgeFloats[2], ridgeFloats[3]),
            ridge1: SIMD4<Float>(ridgeFloats[4], ridgeFloats[5], ridgeFloats[6], ridgeFloats[7]),
            ridge2: SIMD4<Float>(ridgeFloats[8], ridgeFloats[9], ridgeFloats[10], ridgeFloats[11])
        )
    }
}
