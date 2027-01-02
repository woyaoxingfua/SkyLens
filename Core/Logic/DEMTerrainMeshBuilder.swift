//
//  DEMTerrainMeshBuilder.swift
//  Core / Logic  [App + Widget 共用]
//
//  将规则 DEM 高程网格双线性插值为 3D 物理浮雕网格（位置/法线/海拔/坡度/索引），
//  并提供昼夜光照方向与相机参数纯函数。
//
//  Core 纪律：仅 import Foundation / simd；无 UIKit / SwiftUI / Metal / Date()。
//

import Foundation
import simd

/// 3D DEM 地形网格数据（并行数组，避免跨语言 struct padding 歧义）。
struct DEMTerrainMeshData: Equatable, Sendable {
    let gridSize: Int
    /// 顶点世界坐标（X ∈ [-1, 1] 西→东，Z ∈ [-1, 1] 北→南，Y 为映射后的物理浮雕高度）。
    let positions: [SIMD3<Float>]
    /// 归一化中心差分法线（保证 y > 0 且有限）。
    let normals: [SIMD3<Float>]
    /// 每个顶点的真实海拔（米）。
    let elevations: [Float]
    /// 每个顶点的坡度因子（0 = 平坦，1 = 陡壁）。
    let slopes: [Float]
    /// 逆时针（CCW）三角形索引，数量为 `(gridSize - 1)² × 6`。
    let indices: [UInt32]
    let minElevation: Float
    let maxElevation: Float
    let verticalScale: Float
}

/// 相机参数（纯值，无视图依赖）。
struct DEMCameraParameters: Equatable, Sendable {
    let eye: SIMD3<Float>
    let target: SIMD3<Float>
    let up: SIMD3<Float>
    let fovRadians: Float
    let nearZ: Float
    let farZ: Float
}

/// DEM 物理浮雕网格、光照与相机计算器（纯函数）。
enum DEMTerrainMeshBuilder {

    /// 将规则 `ElevationGrid` 双线性插值为平滑 3D 网格。
    static func buildMesh(from grid: ElevationGrid, resolution: Int = 33) -> DEMTerrainMeshData {
        let safeRes = Swift.max(2, Swift.min(129, resolution))
        let srcRows = Swift.max(2, grid.rows)
        let srcCols = Swift.max(2, grid.columns)
        let hasValidGrid = grid.elevations.count >= srcRows * srcCols

        let baseMin: Double
        let baseMax: Double
        if grid.minElevation.isFinite && grid.maxElevation.isFinite {
            baseMin = grid.minElevation
            baseMax = Swift.max(grid.minElevation, grid.maxElevation)
        } else {
            let finiteVals = grid.elevations.filter { $0.isFinite }
            baseMin = finiteVals.min() ?? 0
            baseMax = finiteVals.max() ?? baseMin
        }
        let spanMeters = Swift.max(0.0, baseMax - baseMin)

        // 浮雕缩放：平原保持低矮平整，1200m 高山产生清晰立体起伏。
        let verticalScaleDouble = Swift.min(0.76, Swift.max(0.010, spanMeters / 1650.0))
        let verticalScale = Float(verticalScaleDouble)

        func sampleSource(row: Int, col: Int) -> Double {
            guard hasValidGrid else { return baseMin }
            let rr = Swift.max(0, Swift.min(srcRows - 1, row))
            let cc = Swift.max(0, Swift.min(srcCols - 1, col))
            let value = grid.elevations[rr * srcCols + cc]
            return value.isFinite ? value : baseMin
        }

        func bilinearElevation(u: Double, v: Double) -> Double {
            let fx = u * Double(srcCols - 1)
            let fz = v * Double(srcRows - 1)
            let c0 = Int(floor(fx))
            let r0 = Int(floor(fz))
            let c1 = Swift.min(srcCols - 1, c0 + 1)
            let r1 = Swift.min(srcRows - 1, r0 + 1)
            let tx = fx - Double(c0)
            let tz = fz - Double(r0)

            let h00 = sampleSource(row: r0, col: c0)
            let h10 = sampleSource(row: r0, col: c1)
            let h01 = sampleSource(row: r1, col: c0)
            let h11 = sampleSource(row: r1, col: c1)

            let top = h00 + (h10 - h00) * tx
            let bottom = h01 + (h11 - h01) * tx
            let interpolated = top + (bottom - top) * tz
            return interpolated.isFinite ? interpolated : baseMin
        }

        let totalVertices = safeRes * safeRes
        var positions: [SIMD3<Float>] = []
        var elevations: [Float] = []
        positions.reserveCapacity(totalVertices)
        elevations.reserveCapacity(totalVertices)

        let denom = Double(safeRes - 1)
        let normSpan = Swift.max(1.0, spanMeters)

        for row in 0..<safeRes {
            let v = Double(row) / denom
            let worldZ = Float(v * 2.0 - 1.0)
            for col in 0..<safeRes {
                let u = Double(col) / denom
                let worldX = Float(u * 2.0 - 1.0)
                let elev = bilinearElevation(u: u, v: v)
                let ratio: Double
                if spanMeters < 1e-3 {
                    ratio = 0.0
                } else {
                    ratio = Swift.max(0.0, Swift.min(1.0, (elev - baseMin) / normSpan))
                }
                let worldY = Float(ratio * verticalScaleDouble)
                positions.append(SIMD3<Float>(worldX, worldY, worldZ))
                elevations.append(Float(elev))
            }
        }

        let step = Float(2.0 / denom)
        var normals: [SIMD3<Float>] = []
        var slopes: [Float] = []
        normals.reserveCapacity(totalVertices)
        slopes.reserveCapacity(totalVertices)

        for row in 0..<safeRes {
            let rUp = Swift.max(0, row - 1)
            let rDown = Swift.min(safeRes - 1, row + 1)
            let dzSpan = Float(rDown - rUp) * step
            for col in 0..<safeRes {
                let cLeft = Swift.max(0, col - 1)
                let cRight = Swift.min(safeRes - 1, col + 1)
                let dxSpan = Float(cRight - cLeft) * step

                let hLeft = positions[row * safeRes + cLeft].y
                let hRight = positions[row * safeRes + cRight].y
                let hUp = positions[rUp * safeRes + col].y
                let hDown = positions[rDown * safeRes + col].y

                let dhdX = dxSpan > 1e-6 ? (hRight - hLeft) / dxSpan : 0
                let dhdZ = dzSpan > 1e-6 ? (hDown - hUp) / dzSpan : 0

                let rawNormal = SIMD3<Float>(-dhdX, 1.0, -dhdZ)
                let len = simd_length(rawNormal)
                let unitNormal: SIMD3<Float>
                if len.isFinite && len > 1e-6 {
                    unitNormal = rawNormal / len
                } else {
                    unitNormal = SIMD3<Float>(0, 1, 0)
                }
                normals.append(unitNormal)
                let clampedY = Swift.max(0.0, Swift.min(1.0, unitNormal.y))
                slopes.append(1.0 - clampedY)
            }
        }

        let quadCount = (safeRes - 1) * (safeRes - 1)
        var indices: [UInt32] = []
        indices.reserveCapacity(quadCount * 6)
        for row in 0..<(safeRes - 1) {
            for col in 0..<(safeRes - 1) {
                let topLeft = UInt32(row * safeRes + col)
                let topRight = topLeft + 1
                let bottomLeft = UInt32((row + 1) * safeRes + col)
                let bottomRight = bottomLeft + 1
                // 绕序 CCW，从正上方及南侧观察时正面朝外。
                indices.append(topLeft)
                indices.append(bottomLeft)
                indices.append(topRight)
                indices.append(topRight)
                indices.append(bottomLeft)
                indices.append(bottomRight)
            }
        }

        return DEMTerrainMeshData(
            gridSize: safeRes,
            positions: positions,
            normals: normals,
            elevations: elevations,
            slopes: slopes,
            indices: indices,
            minElevation: Float(baseMin),
            maxElevation: Float(baseMax),
            verticalScale: verticalScale
        )
    }

    /// 由日月高度角与方位角计算主光照方向（指向光源的单位向量）。
    static func lightDirection(solarAltitudeDegrees: Double,
                               solarAzimuthDegrees: Double,
                               moonAltitudeDegrees: Double,
                               moonAzimuthDegrees: Double)
        -> (direction: SIMD3<Float>, isMoonlight: Bool) {
        let safeSunAlt = solarAltitudeDegrees.isFinite ? solarAltitudeDegrees : 40.0
        let useMoon = safeSunAlt < -6.0
        let rawAlt = useMoon ? moonAltitudeDegrees : safeSunAlt
        let rawAz = useMoon ? moonAzimuthDegrees : solarAzimuthDegrees
        let clampedAltDeg = Swift.max(5.0, Swift.min(85.0, rawAlt.isFinite ? rawAlt : 25.0))
        let safeAzDeg = rawAz.isFinite ? rawAz : 180.0

        let altRad = clampedAltDeg * .pi / 180.0
        let azRad = safeAzDeg * .pi / 180.0
        let cosAlt = cos(altRad)
        // 方位角：0=北(-Z), 90=东(+X), 180=南(+Z), 270=西(-X)
        let dir = SIMD3<Float>(
            Float(cosAlt * sin(azRad)),
            Float(sin(altRad)),
            Float(-cosAlt * cos(azRad))
        )
        let len = simd_length(dir)
        let normalized = (len.isFinite && len > 1e-6) ? (dir / len) : SIMD3<Float>(0, 1, 0)
        return (normalized, useMoon)
    }

    /// 根据地形起伏、主峰方位、陀螺仪及手势偏移计算平视/可交互相机参数。
    static func camera(relief: Double,
                       elevation: Double,
                       bearing: Double,
                       roll: Double,
                       pitch: Double,
                       yawOffsetDegrees: Double = 0,
                       pitchOffsetDegrees: Double = 0) -> DEMCameraParameters {
        func finite(_ value: Double) -> Double { value.isFinite ? value : 0 }
        let safeRelief = Swift.max(0.0, finite(relief))
        let safeElev = Swift.max(0.0, finite(elevation))
        let reliefNorm = Swift.min(1.0, Swift.max(safeRelief / 1200.0, safeElev / 2600.0))
        let mountainFactor = reliefNorm * reliefNorm * (3.0 - 2.0 * reliefNorm)

        let clampedRoll = Swift.max(-1.0, Swift.min(1.0, finite(roll)))
        let clampedPitch = Swift.max(-1.0, Swift.min(1.0, finite(pitch)))
        let yawOffset = finite(yawOffsetDegrees)
        let pitchOffset = finite(pitchOffsetDegrees)

        // 默认观山机位：平原保持低机位平视（4.5°–8°），高山自动拉远至网格外缘（>1.414）并适度抬高俯角，
        // 避免高起伏实测网格（如华山）环绕时相机穿入山体或切穿底边露空。
        let yawDeg = -(finite(bearing) + clampedRoll * 5.0 + yawOffset)
        let yawRad = yawDeg * .pi / 180.0
        let distance = 1.06 + mountainFactor * 0.72
        let elevAngleDeg = 4.5 + (1.0 - mountainFactor) * 3.5 + mountainFactor * 9.5 + clampedPitch * 2.0 - pitchOffset * 0.65
        let elevAngleRad = Swift.max(2.0, Swift.min(28.0, elevAngleDeg)) * .pi / 180.0

        let horizDist = distance * cos(elevAngleRad)
        let eyeX = Float(horizDist * sin(yawRad))
        // 高差较大时，视点保持在最高顶点上方，避免环绕到背面时穿山。
        let crest = Swift.min(0.76, safeRelief / 1650.0)
        let eyeY = Float(distance * sin(elevAngleRad) + Swift.max(0.18, crest + 0.08))
        let eyeZ = Float(horizDist * cos(yawRad))

        // 略微抬高目标视点，使远山轮廓自然衔接视平线与天穹。
        let targetY = Float(0.06 + mountainFactor * 0.14)
        let eye = SIMD3<Float>(eyeX, eyeY, eyeZ)
        let target = SIMD3<Float>(0, targetY, 0)

        return DEMCameraParameters(
            eye: eye,
            target: target,
            up: SIMD3<Float>(0, 1, 0),
            fovRadians: Float(50.0 * .pi / 180.0),
            nearZ: 0.05,
            farZ: 20.0
        )
    }
}
