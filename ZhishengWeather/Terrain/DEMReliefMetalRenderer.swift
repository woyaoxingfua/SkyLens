//
//  DEMReliefMetalRenderer.swift
//  ZhishengWeather / Terrain
//
//  Phase 3 引擎 C：真实 DEM 3D 物理浮雕 Metal 渲染器。
//  严格保证 Swift ↔ Metal 结构体 16 字节对齐（全 SIMD4 / float4x4）。
//

import MetalKit
import QuartzCore
import SwiftUI
import UIKit
import simd

/// 与 DEMReliefShaders.metal 中 `DEMUniforms` 逐字节同布局（128 + 112 = 240 bytes）。
struct DEMUniforms {
    var viewProjection: simd_float4x4 = matrix_identity_float4x4
    var cameraPosStyle: SIMD4<Float> = .zero     // xyz = cameraPos, w = styleMode (0=自然, 1=白模)
    var lightDirIntensity: SIMD4<Float> = .zero  // xyz = 光源方向, w = 强度
    var lightColorFlash: SIMD4<Float> = .zero    // rgb = 光色, w = 雷暴闪光
    var ambientSkyColor: SIMD4<Float> = .zero    // rgb = 天光色, w = 地面反弹系数
    var fogColorDensity: SIMD4<Float> = .zero    // rgb = 雾色, w = 雾浓度
    var weatherParams: SIMD4<Float> = .zero      // x = rain, y = snow, z = isDay, w = time
    var elevationParams: SIMD4<Float> = .zero    // x = minElev, y = maxElev, z = contourInterval, w = isMoon
}

/// 紧致 32 字节顶点格式（与 `DEMVertexIn` 一一对应）。
struct DEMPackedVertex {
    var posElev: SIMD4<Float>
    var normalSlope: SIMD4<Float>
}

final class DEMReliefMetalRenderer: NSObject, MTKViewDelegate {

    private static let programs = WeatherPipelineCache()
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue?
    private let pipelineState: MTLRenderPipelineState?
    private let depthState: MTLDepthStencilState?

    private var vertexBuffer: MTLBuffer?
    private var indexBuffer: MTLBuffer?
    private var indexCount: Int = 0
    private var minElevation: Float = 0
    private var maxElevation: Float = 100

    private var site: TerrainSite
    private var state: AtmosphereVisualState
    private var style: TerrainMapStyle
    private var startTime: CFTimeInterval = CACurrentMediaTime()

    /// 省电闸门：仅可见 + 前台时为 true。
    var isActive: Bool = true

    init(device: MTLDevice,
         site: TerrainSite,
         state: AtmosphereVisualState,
         style: TerrainMapStyle) {
        self.device = device
        self.site = site
        self.state = state
        self.style = style
        self.commandQueue = device.makeCommandQueue()
        self.pipelineState = Self.programs.pipeline(device, key: "relief") {
            Self.makePipeline(device: device)
        }

        let depthDesc = MTLDepthStencilDescriptor()
        depthDesc.depthCompareFunction = .less
        depthDesc.isDepthWriteEnabled = true
        self.depthState = device.makeDepthStencilState(descriptor: depthDesc)

        super.init()

    }

    func update(site: TerrainSite, state: AtmosphereVisualState, style: TerrainMapStyle) -> Bool {
        guard self.site != site || self.state != state || self.style != style else { return false }
        self.site = site
        self.state = state
        self.style = style
        return true
    }

    func updateMesh(_ mesh: DEMTerrainMeshData) {
        guard !mesh.positions.isEmpty,
              mesh.positions.count == mesh.normals.count,
              mesh.positions.count == mesh.elevations.count,
              mesh.positions.count == mesh.slopes.count,
              !mesh.indices.isEmpty else {
            return
        }

        var packed: [DEMPackedVertex] = []
        packed.reserveCapacity(mesh.positions.count)
        for idx in 0..<mesh.positions.count {
            let p = mesh.positions[idx]
            let n = mesh.normals[idx]
            packed.append(DEMPackedVertex(
                posElev: SIMD4<Float>(p.x, p.y, p.z, mesh.elevations[idx]),
                normalSlope: SIMD4<Float>(n.x, n.y, n.z, mesh.slopes[idx])
            ))
        }

        let vertexBytes = packed.count * MemoryLayout<DEMPackedVertex>.stride
        let indexBytes = mesh.indices.count * MemoryLayout<UInt32>.stride
        guard vertexBytes > 0, indexBytes > 0 else { return }

        guard let vBuf = packed.withUnsafeBytes({ pointer -> MTLBuffer? in
            guard let base = pointer.baseAddress else { return nil }
            return device.makeBuffer(bytes: base, length: vertexBytes, options: .storageModeShared)
        }),
              let iBuf = mesh.indices.withUnsafeBytes({ pointer -> MTLBuffer? in
            guard let base = pointer.baseAddress else { return nil }
            return device.makeBuffer(bytes: base, length: indexBytes, options: .storageModeShared)
        }) else {
            return
        }

        self.vertexBuffer = vBuf
        self.indexBuffer = iBuf
        self.indexCount = mesh.indices.count
        self.minElevation = mesh.minElevation
        self.maxElevation = Swift.max(mesh.minElevation, mesh.maxElevation)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        // 宽高比在 draw(in:) 中实时计算，无需重建缓冲。
    }

    func draw(in view: MTKView) {
        guard isActive,
              let commandQueue,
              let pipelineState,
              let depthState,
              let vertexBuffer,
              let indexBuffer,
              indexCount > 0,
              let drawable = view.currentDrawable,
              let renderPass = view.currentRenderPassDescriptor else {
            return
        }
        let size = view.drawableSize
        guard size.width >= 1, size.height >= 1 else { return }

        let aspect = Float(size.width / size.height)
        let elapsed = view.enableSetNeedsDisplay ? 0 : Float(CACurrentMediaTime() - startTime)
        var uniforms = buildUniforms(aspect: aspect, elapsed: elapsed)

        renderPass.colorAttachments[0].loadAction = .clear
        renderPass.colorAttachments[0].storeAction = .store
        renderPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        renderPass.depthAttachment.loadAction = .clear
        renderPass.depthAttachment.storeAction = .dontCare
        renderPass.depthAttachment.clearDepth = 1.0

        guard let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPass) else {
            return
        }

        encoder.setRenderPipelineState(pipelineState)
        encoder.setDepthStencilState(depthState)
        encoder.setCullMode(.back)
        encoder.setFrontFacing(.counterClockwise)
        encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<DEMUniforms>.stride, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<DEMUniforms>.stride, index: 1)
        encoder.drawIndexedPrimitives(type: .triangle,
                                      indexCount: indexCount,
                                      indexType: .uint32,
                                      indexBuffer: indexBuffer,
                                      indexBufferOffset: 0)
        encoder.endEncoding()

        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    // MARK: - Uniform 构建

    private func buildUniforms(aspect: Float, elapsed: Float) -> DEMUniforms {
        let cam = DEMTerrainMeshBuilder.camera(relief: site.relief,
                                               elevation: site.elevation,
                                               bearing: site.bearing,
                                               roll: state.roll,
                                               pitch: state.pitch,
                                               yawOffsetDegrees: state.cameraYawOffsetDegrees,
                                               pitchOffsetDegrees: state.cameraPitchOffsetDegrees)
        let proj = Self.perspective(fovY: cam.fovRadians,
                                    aspect: Swift.max(0.25, aspect),
                                    nearZ: cam.nearZ,
                                    farZ: cam.farZ)
        let viewMat = Self.lookAt(eye: cam.eye, target: cam.target, up: cam.up)
        let viewProj = simd_mul(proj, viewMat)

        let lightInfo = DEMTerrainMeshBuilder.lightDirection(
            solarAltitudeDegrees: state.solarAltitudeDegrees,
            solarAzimuthDegrees: state.solarAzimuthDegrees,
            moonAltitudeDegrees: state.moonAltitudeDegrees,
            moonAzimuthDegrees: state.moonAzimuthDegrees
        )

        let unit = { (v: Double) -> Double in Swift.max(0.0, Swift.min(1.0, v)) }
        let dayFactor = Float(unit((state.solarAltitudeDegrees + 12.0) / 22.0))
        let warmFactor = Float(unit(1.0 - Swift.abs(state.solarAltitudeDegrees - 3.0) / 14.0))
        let cloudDim = Float(unit(state.cloudCover))
        let wet = Float(unit(state.rainIntensity))
        let snow = Float(unit(state.snowIntensity))

        let lighting = TerrainLighting(state, style: style)
        let fogRGB = Self.rgbComponents(of: lighting.fog)

        let lightColor: SIMD3<Float>
        let ambientSky: SIMD3<Float>
        let lightPower: Float
        let nightAmbient = SIMD3<Float>(0.11, 0.15, 0.26)
        let twilightAmbient = SIMD3<Float>(0.24, 0.27, 0.44)
        let dayAmbient = SIMD3<Float>(0.42, 0.50, 0.62)
        let clearFactor = (1.0 - cloudDim * 0.65) * (1.0 - wet * 0.65)
        let moonPower = Float(0.45 + 0.35 * unit(state.moonIllumination))

        if lightInfo.isMoonlight {
            // 维持 DEMTerrainMeshBuilder.lightDirection 的 -6° 月光切换契约，
            // 仅在渲染侧将 [-12°, -6°) 的天光平滑过渡到民用暮光起点。
            let preDawnRaw = Float(unit((state.solarAltitudeDegrees + 12.0) / 6.0))
            let preDawn = preDawnRaw * preDawnRaw * (3.0 - 2.0 * preDawnRaw)
            lightColor = simd_mix(SIMD3<Float>(0.68, 0.78, 0.98),
                                  SIMD3<Float>(0.78, 0.72, 0.88),
                                  SIMD3<Float>(repeating: preDawn * 0.55 * clearFactor))
            ambientSky = simd_mix(nightAmbient,
                                  twilightAmbient * 0.88,
                                  SIMD3<Float>(repeating: preDawn * 0.75))
            lightPower = moonPower
        } else {
            // 民用暮光区间（solarAlt ∈ [-6°, 0°]）：用蓝调/玫瑰紫天光平滑衔接夜间与日间，避免偏暗灰死区间。
            let twilightRaw = Float(unit((state.solarAltitudeDegrees + 6.0) / 6.0))
            let twilightT = twilightRaw * twilightRaw * (3.0 - 2.0 * twilightRaw)
            let dayLiftRaw = Float(unit(state.solarAltitudeDegrees / 14.0))
            let dayLift = dayLiftRaw * dayLiftRaw * (3.0 - 2.0 * dayLiftRaw)
            let roseBell = Float(unit(1.0 - Swift.abs(state.solarAltitudeDegrees + 2.2) / 4.2))
            let roseTint = SIMD3<Float>(0.09, 0.035, 0.025) * (roseBell * roseBell * (3.0 - 2.0 * roseBell) * clearFactor)

            let noonColor = SIMD3<Float>(1.0, 0.97, 0.92)
            let goldenColor = SIMD3<Float>(1.0, 0.64, 0.34)
            let twilightLight = SIMD3<Float>(0.88, 0.66, 0.72)
            let solarColor = simd_mix(noonColor, goldenColor, SIMD3<Float>(repeating: warmFactor * (1.0 - wet * 0.7)))
            lightColor = simd_mix(twilightLight, solarColor, SIMD3<Float>(repeating: twilightT))

            let baseTwilightAmbient = simd_mix(twilightAmbient * 0.66, twilightAmbient, SIMD3<Float>(repeating: twilightT)) + roseTint
            ambientSky = simd_mix(baseTwilightAmbient,
                                  dayAmbient,
                                  SIMD3<Float>(repeating: dayLift * (0.45 + 0.55 * dayFactor)))

            let solarPower = (1.15 - cloudDim * 0.45 - wet * 0.22) * (0.58 + 0.42 * dayFactor)
            lightPower = moonPower + (solarPower - moonPower) * twilightT
        }

        // 显式闪光优先；未注入时雷暴下给予轻柔偶发脉冲。
        let flash: Float
        if state.lightningFlash > 0 {
            flash = Float(unit(state.lightningFlash))
        } else if state.thunderstorm {
            let wave = sin(elapsed * 2.1) * sin(elapsed * 7.3)
            flash = wave > 0.96 ? Float((wave - 0.96) / 0.04) * 0.65 : 0
        } else {
            flash = 0
        }

        let elevSpan = Swift.max(1.0, maxElevation - minElevation)
        let contourInterval: Float
        if elevSpan >= 1000 {
            contourInterval = 100
        } else if elevSpan >= 350 {
            contourInterval = 50
        } else if elevSpan >= 120 {
            contourInterval = 25
        } else {
            contourInterval = 10
        }

        return DEMUniforms(
            viewProjection: viewProj,
            cameraPosStyle: SIMD4<Float>(cam.eye.x, cam.eye.y, cam.eye.z, style == .white ? 1.0 : 0.0),
            lightDirIntensity: SIMD4<Float>(lightInfo.direction.x, lightInfo.direction.y, lightInfo.direction.z, lightPower),
            lightColorFlash: SIMD4<Float>(lightColor.x, lightColor.y, lightColor.z, flash),
            ambientSkyColor: SIMD4<Float>(ambientSky.x, ambientSky.y, ambientSky.z, 0.38),
            fogColorDensity: SIMD4<Float>(fogRGB.x, fogRGB.y, fogRGB.z, Float(unit(lighting.haze))),
            weatherParams: SIMD4<Float>(wet, snow, state.isDay ? 1.0 : 0.0, elapsed),
            elevationParams: SIMD4<Float>(minElevation, maxElevation, contourInterval, lightInfo.isMoonlight ? 1.0 : 0.0)
        )
    }

    // MARK: - 管道与矩阵辅助

    private static func makePipeline(device: MTLDevice) -> MTLRenderPipelineState? {
        guard let library = device.makeDefaultLibrary(),
              let vertexFunc = library.makeFunction(name: "dem_terrain_vertex"),
              let fragmentFunc = library.makeFunction(name: "dem_terrain_fragment") else {
            return nil
        }

        let vertexDesc = MTLVertexDescriptor()
        vertexDesc.attributes[0].format = .float4
        vertexDesc.attributes[0].offset = 0
        vertexDesc.attributes[0].bufferIndex = 0
        vertexDesc.attributes[1].format = .float4
        vertexDesc.attributes[1].offset = MemoryLayout<SIMD4<Float>>.stride
        vertexDesc.attributes[1].bufferIndex = 0
        vertexDesc.layouts[0].stride = MemoryLayout<DEMPackedVertex>.stride
        vertexDesc.layouts[0].stepFunction = .perVertex

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertexFunc
        desc.fragmentFunction = fragmentFunc
        desc.vertexDescriptor = vertexDesc
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        desc.colorAttachments[0].isBlendingEnabled = true
        desc.colorAttachments[0].rgbBlendOperation = .add
        desc.colorAttachments[0].alphaBlendOperation = .add
        desc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        desc.colorAttachments[0].sourceAlphaBlendFactor = .one
        desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        desc.depthAttachmentPixelFormat = .depth32Float

        return try? device.makeRenderPipelineState(descriptor: desc)
    }

    /// 右手坐标系 → Metal NDC（Z ∈ [0, 1]）。
    static func perspective(fovY: Float, aspect: Float, nearZ: Float, farZ: Float) -> simd_float4x4 {
        let f = 1.0 / tan(fovY * 0.5)
        let denom = nearZ - farZ
        return simd_float4x4(columns: (
            SIMD4<Float>(f / aspect, 0, 0, 0),
            SIMD4<Float>(0, f, 0, 0),
            SIMD4<Float>(0, 0, farZ / denom, -1),
            SIMD4<Float>(0, 0, (farZ * nearZ) / denom, 0)
        ))
    }

    /// 右手系 lookAt 矩阵。
    static func lookAt(eye: SIMD3<Float>, target: SIMD3<Float>, up: SIMD3<Float>) -> simd_float4x4 {
        let forward = simd_normalize(target - eye)
        let right = simd_normalize(simd_cross(forward, up))
        let camUp = simd_cross(right, forward)
        return simd_float4x4(columns: (
            SIMD4<Float>(right.x, camUp.x, -forward.x, 0),
            SIMD4<Float>(right.y, camUp.y, -forward.y, 0),
            SIMD4<Float>(right.z, camUp.z, -forward.z, 0),
            SIMD4<Float>(-simd_dot(right, eye), -simd_dot(camUp, eye), simd_dot(forward, eye), 1)
        ))
    }

    private static func rgbComponents(of color: Color) -> SIMD3<Float> {
        let uiColor = UIColor(color)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        if uiColor.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return SIMD3<Float>(Float(r), Float(g), Float(b))
        }
        return SIMD3<Float>(0.35, 0.42, 0.52)
    }
}
