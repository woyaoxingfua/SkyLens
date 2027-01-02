import Foundation
import MetalKit
import SwiftUI
import simd

private enum GeoFailure: Error { case invalid, unavailable }
private typealias Point2 = SIMD2<Double>
private struct TileBytes {
  var rest: ArraySlice<UInt8>
  mutating func number() throws -> Int {
    var result = 0
    for shift in stride(from: 0, to: 64, by: 7) {
      guard let b = rest.popFirst() else { throw GeoFailure.invalid }
      guard shift < 63 else { throw GeoFailure.invalid }
      result |= Int(b & 127) << shift
      if b < 128 { return result }
    }
    throw GeoFailure.invalid
  }
  mutating func next() throws -> (Int, Int, ArraySlice<UInt8>) {
    let tag = try number()
    let field = tag >> 3
    let wire = tag & 7
    if wire == 0 { return (field, try number(), []) }
    guard [1, 2, 5].contains(wire) else { throw GeoFailure.invalid }
    let size = wire == 2 ? try number() : (wire == 1 ? 8 : 4)
    guard size >= 0 && size <= rest.count else { throw GeoFailure.invalid }
    let data = rest.prefix(size)
    rest = rest.dropFirst(size)
    return (field, 0, data)
  }
  static func value(_ bytes: ArraySlice<UInt8>) throws -> String {
    var r = TileBytes(rest: bytes)
    let (k, v, d) = try r.next()
    switch k {
    case 1: return String(decoding: d, as: UTF8.self)
    case 2 where d.count == 4:
      return String(Float(bitPattern: d.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
    case 3 where d.count == 8:
      return String(Double(bitPattern: d.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }))
    case 6: return String((v >> 1) ^ -(v & 1))
    default: return String(v)
    }
  }
  static func decode(
    _ data: Data, origin: Point2, span: Double,
    paint: (String, String, Double, Double, [[Point2]]) -> Void
  ) throws {
    var tile = TileBytes(rest: Array(data)[...])
    while !tile.rest.isEmpty {
      let (k, _, d) = try tile.next()
      if k != 3 { continue }
      var layer = TileBytes(rest: d)
      var name = ""
      var extent = 4096
      var keys = [String]()
      var values = [String]()
      var items = [ArraySlice<UInt8>]()
      while !layer.rest.isEmpty {
        let (i, v, part) = try layer.next()
        switch i {
        case 1: name = String(decoding: part, as: UTF8.self)
        case 2: items.append(part)
        case 3: keys.append(String(decoding: part, as: UTF8.self))
        case 4: values.append(try value(part))
        case 5: extent = v
        default: break
        }
      }
      guard extent > 0, extent <= 65536,
        ["building", "water", "waterway", "transportation", "landuse", "landcover", "park"]
          .contains(name)
      else { continue }
      for item in items {
        var feature = TileBytes(rest: item)
        var geom = TileBytes(rest: [])
        var kind = ""
        var height = 5.0
        var heightProvided = false
        var minHeight = 0.0
        var minHeightProvided = false
        var levels = 0.0
        var tunnel = false
        while !feature.rest.isEmpty {
          let (j, _, part) = try feature.next()
          if j == 4 { geom.rest = part }
          if j == 2 {
            var tags = TileBytes(rest: part)
            while !tags.rest.isEmpty {
              let a = try tags.number()
              let b = try tags.number()
              guard keys.indices.contains(a), values.indices.contains(b) else {
                throw GeoFailure.invalid
              }
              switch keys[a] {
              case "class": kind = values[b]
              case "render_height":
                // 仅当显式给出有限的 render_height 才视为有效，避免缺失时被回落值覆盖
                if let v = Double(values[b]), v.isFinite {
                  height = v
                  heightProvided = true
                }
              case "render_min_height":
                if let v = Double(values[b]), v.isFinite, v >= 0 {
                  minHeight = min(798, v)
                  minHeightProvided = true
                }
              case "building:levels":
                if let v = Double(values[b]), v.isFinite, v > 0 { levels = v }
              case "brunnel": tunnel = values[b] == "tunnel"
              default: break
              }
            }
          }
        }
        if tunnel { continue }
        // 高度解析：显式 render_height 优先；否则按楼层数 × 3.3 估算；最后默认 5m。
        if !heightProvided { height = levels > 0 ? levels * 3.3 : 5.0 }
        if !minHeight.isFinite || minHeight < 0 { minHeight = 0 }
        minHeight = min(798, max(0, minHeight))
        if !height.isFinite { height = 5 }
        // 有效 render_min_height 时，确保屋顶至少高出基座 2m，防止倒挂
        if minHeightProvided, height < minHeight + 2 { height = max(height, minHeight + 2) }
        height = min(800, max(2, height))
        try Task.checkCancellation()
        var lines = [[Point2]]()
        var cursor = Point2.zero
        while !geom.rest.isEmpty {
          let op = try geom.number()
          let id = op & 7
          if id == 7 { continue }
          guard id == 1 || id == 2, op > 0, op >> 3 <= geom.rest.count / 2 else {
            throw GeoFailure.invalid
          }
          for _ in 0..<(op >> 3) {
            let a = try geom.number()
            let b = try geom.number()
            cursor += Point2(Double((a >> 1) ^ -(a & 1)), Double((b >> 1) ^ -(b & 1)))
            if id == 1 { lines.append([]) }
            guard !lines.isEmpty, simd_length(cursor) < Double(extent) * 4 else {
              throw GeoFailure.invalid
            }
            let q = origin + cursor * (span / Double(extent))
            lines[lines.count - 1].append(Point2(q.x, -q.y))
          }
        }
        paint(name, kind, height, minHeight, lines)
      }
    }
  }
}

private typealias Vertex = SIMD4<Float>
private struct LocalMesh: Sendable {
  let vertices: [Vertex], land: [UInt8], surface: [UInt8], heights: [Float]
  let altitude: Float, count: Int, coverage: Int, elevationAvailable: Bool
}
private final class LocalBuilder {
  // 1536 × 1536 栅格 = 2_359_296 像元（世界范围 6144m × 6144m，4m/像元）
  var landKind = [UInt8](repeating: 0, count: 1536 * 1536)
  var roadMask = [UInt8](repeating: 0, count: 1536 * 1536)
  var markingMask = [UInt8](repeating: 0, count: 1536 * 1536)
  var buildingAO = [UInt8](repeating: 0, count: 1536 * 1536)
  var heights = [Float](repeating: 0, count: 1536 * 1536)
  var vertices = [Vertex]()
  let grid: ElevationGrid?
  var count = 0, altitude = 95.0
  private struct BuildingCandidate {
    let ring: [Point2]
    let center: Point2
    let height: Double
    let minHeight: Double
    let key: Int
  }
  private struct TreeCandidate {
    let i: Int
    let j: Int
    let distance: Double
  }
  private var buildings = [Int: BuildingCandidate]()
  init(grid: ElevationGrid?) { self.grid = grid }
  /// 地表用途优先级：水体 > 公园林地 > 农田草地 > 住宅街区 > 默认。
  /// 高优先级覆盖低优先级，避免公园被后绘的住宅区吞掉。
  private static func landRank(_ label: UInt8) -> Int {
    switch label {
    case 255: return 4
    case 70: return 3
    case 30: return 2
    case 145: return 1
    default: return 0
    }
  }
  func elevation(_ p: Point2) -> Double {
    guard let g = grid else { return 0 }
    let step = g.spanKilometers * 1000 / 8
    let x = min(7.999, max(0, 4 + p.x / step))
    let y = min(7.999, max(0, 4 - p.y / step))
    let i = Int(x)
    let j = Int(y)
    let u = x - Double(i)
    let v = y - Double(j)
    func row(_ r: Int) -> Double {
      let k = r * 9 + i
      return (1 - u) * g.elevations[k] + u * g.elevations[k + 1]
    }
    return row(j) * (1 - v) + row(j + 1) * v - g.elevations[40]
  }
  func vertex(_ p: Point2, _ z: Double, _ material: Double) -> Vertex {
    Vertex(Float(p.x), Float(p.y), Float(z), Float(material))
  }
  /// 收集建筑候选并按同网格中心点去重：保留更高的建筑（等高时保留顶点更多者）。
  func building(_ ring: [Point2], _ height: Double, _ minHeight: Double) {
    guard ring.count <= 256 else { return }
    let center = ring.reduce(.zero, +) / Double(ring.count)
    guard simd_length(center) < 2300 else { return }
    let key = Int(center.x.rounded()) * 100000 + Int(center.y.rounded())
    let candidate = BuildingCandidate(
      ring: ring, center: center, height: height, minHeight: minHeight, key: key)
    if let existing = buildings[key] {
      if height > existing.height || (height == existing.height && ring.count > existing.ring.count)
      {
        buildings[key] = candidate
      }
    } else {
      buildings[key] = candidate
    }
  }
  func pix(_ p: Point2) -> Point2 { p / 4 + 768 }
  func surface(
    _ layer: String, _ kind: String, _ height: Double, _ minHeight: Double, _ lines: [[Point2]]
  ) {
    if layer == "building" {
      for ring in lines where ring.count >= 3 { building(ring, height, minHeight) }
      return
    }
    if layer == "transportation" || layer == "waterway" {
      let water = layer == "waterway"
      if !water && ["rail", "aerialway", "ferry"].contains(kind) { return }
      let major = ["motorway", "primary", "trunk", "secondary"].contains(kind)
      let radius = major ? 1.55 : (water && kind == "river" ? 2 : 0.68)
      for ring in lines {
        var traveled = 0.0
        for (a, b) in zip(ring, ring.dropFirst()) {
          let p = pix(a)
          let q = pix(b)
          let length = simd_length(q - p)
          let steps = max(1, Int(ceil(length * 1.75)))
          for t in 0...steps {
            let pt = p + (q - p) * (Double(t) / Double(steps))
            let x = Int(pt.x)
            let y = Int(pt.y)
            traveled += length / Double(steps + 1)
            if x < 3 || y < 3 || x >= 1533 || y >= 1533 { continue }
            let lamp = major && traveled > 12
            if lamp { traveled = 0 }
            for j in y - 2...y + 2 {
              for i in x - 2...x + 2 {
                let r = simd_length(Point2(Double(i) + 0.5, Double(j) + 0.5) - pt)
                let index = j * 1536 + i
                if water {
                  // 水道按优先级写入 landKind（255 最高，不会覆盖已有水体但会覆盖更低用途）
                  if r < radius, Self.landRank(255) > Self.landRank(landKind[index]) {
                    landKind[index] = 255
                  }
                } else {
                  let road = UInt8(255 * max(0, min(1, radius + 0.4 - r)))
                  if road > roadMask[index] { roadMask[index] = road }
                  // 主干道中心线附近写入标线掩码（不再清零通道 G）
                  if major && r < 0.72 {
                    let mark = UInt8(255 * max(0, min(1, (0.72 - r) / 0.72)))
                    if mark > markingMask[index] { markingMask[index] = mark }
                  }
                  // 路灯仅向 markingMask 叠加柔和信号，且限定在路面上（不影响 landKind / 水体掩码）
                  if lamp, roadMask[index] > 40 {
                    let glow = UInt8(150 * exp(-r * r * 0.9))
                    if glow > markingMask[index] { markingMask[index] = glow }
                  }
                }
              }
            }
          }
        }
      }
      return
    }
    let label: UInt8
    if layer == "water" {
      label = 255
    } else if ["forest", "wood", "scrub", "park", "orchard", "grass", "grassland", "meadow"].contains(kind) || layer == "park" {
      label = 70
    } else if ["residential", "industrial", "commercial", "retail", "railway"].contains(kind) {
      label = 145
    } else if ["farmland", "farm", "paddy", "crop"].contains(kind) {
      label = 30
    } else {
      return
    }
    var rows = [Int: [Double]]()
    for ring in lines where ring.count >= 3 {
      guard let last = ring.last else { continue }
      var p = pix(last)
      for point in ring {
        let q = pix(point)
        defer { p = q }
        let lo = max(0, Int(ceil(min(p.y, q.y) - 0.5)))
        let hi = min(1536, Int(ceil(max(p.y, q.y) - 0.5)))
        guard hi > lo else { continue }
        for j in lo..<hi {
          rows[j, default: []].append(p.x + (Double(j) + 0.5 - p.y) * (q.x - p.x) / (q.y - p.y))
        }
      }
    }
    for (j, list) in rows {
      let xs = list.sorted()
      for k in stride(from: 1, to: xs.count, by: 2) {
        let l = max(0, Int(xs[k - 1]))
        let r = min(1536, Int(xs[k]))
        if r > l {
          for i in l..<r {
            let index = j * 1536 + i
            // 只有更高优先级用途才能覆盖，公园不再被住宅区吞掉
            if Self.landRank(label) > Self.landRank(landKind[index]) {
              landKind[index] = label
            }
          }
        }
      }
    }
  }
  // MARK: - 建筑屋顶几何

  /// 清理闭合环：去掉相邻退化点、首尾重复点，并保证至少 3 个顶点。
  private func cleanRing(_ ring: [Point2]) -> [Point2] {
    var out = [Point2]()
    out.reserveCapacity(ring.count)
    for p in ring {
      guard p.x.isFinite, p.y.isFinite else { continue }
      if let last = out.last, simd_length(p - last) < 0.05 { continue }
      out.append(p)
    }
    while out.count >= 2, let first = out.first, let last = out.last,
      simd_length(first - last) < 0.05
    {
      out.removeLast()
    }
    return out.count >= 3 ? out : []
  }
  private static func signedArea(_ polygon: [Point2]) -> Double {
    var sum = 0.0
    var a = polygon[polygon.count - 1]
    for b in polygon {
      sum += a.x * b.y - b.x * a.y
      a = b
    }
    return sum * 0.5
  }
  /// 连续边叉积符号一致即视为凸多边形（CCW 副本上应全为正，允许共线零点）。
  private static func isConvex(_ polygon: [Point2]) -> Bool {
    let n = polygon.count
    guard n >= 3 else { return false }
    var sign = 0
    for i in 0..<n {
      let a = polygon[i]
      let b = polygon[(i + 1) % n]
      let c = polygon[(i + 2) % n]
      let cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
      if abs(cross) < 1e-9 { continue }
      let s = cross > 0 ? 1 : -1
      if sign == 0 { sign = s } else if sign != s { return false }
    }
    return true
  }
  private static func pointInPolygon(_ p: Point2, _ polygon: [Point2]) -> Bool {
    guard polygon.count >= 3 else { return false }
    var inside = false
    var j = polygon.count - 1
    for i in 0..<polygon.count {
      let a = polygon[i]
      let b = polygon[j]
      if (a.y > p.y) != (b.y > p.y) {
        let x = a.x + (p.y - a.y) * (b.x - a.x) / (b.y - a.y)
        if p.x < x { inside.toggle() }
      }
      j = i
    }
    return inside
  }
  /// 仅用于 CCW 三角形的包含测试（含边界），防止耳切出重叠三角形。
  private static func pointInTriangle(
    _ p: Point2, _ a: Point2, _ b: Point2, _ c: Point2
  ) -> Bool {
    let d1 = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
    let d2 = (c.x - b.x) * (p.y - b.y) - (c.y - b.y) * (p.x - b.x)
    let d3 = (a.x - c.x) * (p.y - c.y) - (a.y - c.y) * (p.x - c.x)
    return d1 >= -1e-9 && d2 >= -1e-9 && d3 >= -1e-9
  }
  /// 轻量耳切法：CCW 多边形，带安全迭代上限，失败返回 nil 交由调用方谨慎回退。
  private static func earClip(_ polygon: [Point2]) -> [(Point2, Point2, Point2)]? {
    let n = polygon.count
    guard n >= 3 else { return nil }
    var indices = Array(0..<n)
    var tris = [(Point2, Point2, Point2)]()
    tris.reserveCapacity(n - 2)
    var budget = n * n * 4 + 16
    while indices.count > 3, budget > 0 {
      budget -= 1
      let m = indices.count
      var clipped = false
      for k in 0..<m {
        let ia = indices[(k + m - 1) % m]
        let ib = indices[k]
        let ic = indices[(k + 1) % m]
        let a = polygon[ia]
        let b = polygon[ib]
        let c = polygon[ic]
        let cross = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        guard cross > 1e-9 else { continue }
        var blocked = false
        for idx in indices where idx != ia && idx != ib && idx != ic {
          let p = polygon[idx]
          if p == a || p == b || p == c { continue }
          if pointInTriangle(p, a, b, c) {
            blocked = true
            break
          }
        }
        if blocked { continue }
        tris.append((a, b, c))
        indices.remove(at: k)
        clipped = true
        break
      }
      if !clipped { return nil }
    }
    guard indices.count == 3 else { return nil }
    let a = polygon[indices[0]]
    let b = polygon[indices[1]]
    let c = polygon[indices[2]]
    let cross = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
    if cross > 1e-9 { tris.append((a, b, c)) }
    return tris
  }
  private static func centerFan(_ polygon: [Point2], _ center: Point2) -> [(Point2, Point2, Point2)] {
    let n = polygon.count
    guard n >= 3 else { return [] }
    var tris = [(Point2, Point2, Point2)]()
    tris.reserveCapacity(n)
    for i in 0..<n {
      tris.append((center, polygon[i], polygon[(i + 1) % n]))
    }
    return tris
  }
  /// 屋顶三角化：凸多边形用 clean[0] 扇形（n-2 个三角形）；凹多边形不超过 64 点时耳切；
  /// 其余情况仅当形心位于多边形内部才回退中心扇形，否则放弃屋顶避免破面。
  private static func roofTriangles(
    _ ring: [Point2], center: Point2
  ) -> [(Point2, Point2, Point2)] {
    guard ring.count >= 3 else { return [] }
    let area = signedArea(ring)
    guard abs(area) > 1e-6 else { return [] }
    let ordered: [Point2] = area > 0 ? ring : Array(ring.reversed())
    if isConvex(ordered) {
      var tris = [(Point2, Point2, Point2)]()
      tris.reserveCapacity(ordered.count - 2)
      for i in 1..<(ordered.count - 1) {
        tris.append((ordered[0], ordered[i], ordered[i + 1]))
      }
      return tris
    }
    if ordered.count <= 64, let clipped = earClip(ordered) { return clipped }
    return pointInPolygon(center, ordered) ? centerFan(ordered, center) : []
  }
  /// 将建筑 footprint 扫描线光栅化到 heights 与 buildingAO（内部接触阴影）。
  private func rasterize(_ clean: [Point2], height: Double) {
    var rows = [Int: [Double]]()
    var a = clean[clean.count - 1]
    for b in clean {
      let p = pix(a)
      let q = pix(b)
      a = b
      guard abs(q.y - p.y) > 1e-9 else { continue }
      let lo = max(0, Int(ceil(min(p.y, q.y) - 0.5)))
      let hi = min(1536, Int(ceil(max(p.y, q.y) - 0.5)))
      guard hi > lo else { continue }
      for j in lo..<hi {
        rows[j, default: []].append(p.x + (Double(j) + 0.5 - p.y) * (q.x - p.x) / (q.y - p.y))
      }
    }
    let hf = Float(height)
    let ao = UInt8(min(220, Int(min(1.0, height / 18.0) * 185)))
    for (j, list) in rows {
      let xs = list.sorted()
      guard xs.count >= 2 else { continue }
      let base = j * 1536
      for k in stride(from: 1, to: xs.count, by: 2) {
        let l = max(0, Int(xs[k - 1].rounded(.down)))
        let r = min(1536, Int(xs[k].rounded(.up)))
        guard r > l else { continue }
        for i in l..<r {
          let idx = base + i
          if hf > heights[idx] { heights[idx] = hf }
          if ao > buildingAO[idx] { buildingAO[idx] = ao }
        }
      }
    }
  }
  /// 建筑完成后，从 footprint 外侧做 3 圈 4 邻域衰减传播（135 / 78 / 36），
  /// 只遍历边界队列，避免全图逐像元邻域扫描。
  private func bloomContactShadow() {
    let n = 1536
    var frontier = [Int32]()
    frontier.reserveCapacity(16_384)
    for j in 0..<n {
      let row = j * n
      for i in 0..<n {
        let idx = row + i
        guard heights[idx] > 0 else { continue }
        if i > 0, heights[idx - 1] <= 0, buildingAO[idx - 1] == 0 { frontier.append(Int32(idx - 1)) }
        if i < n - 1, heights[idx + 1] <= 0, buildingAO[idx + 1] == 0 {
          frontier.append(Int32(idx + 1))
        }
        if j > 0, heights[idx - n] <= 0, buildingAO[idx - n] == 0 { frontier.append(Int32(idx - n)) }
        if j < n - 1, heights[idx + n] <= 0, buildingAO[idx + n] == 0 {
          frontier.append(Int32(idx + n))
        }
      }
    }
    for value in [UInt8(135), UInt8(78), UInt8(36)] {
      guard !frontier.isEmpty else { break }
      var next = [Int32]()
      next.reserveCapacity(frontier.count * 2)
      for raw in frontier {
        let idx = Int(raw)
        guard buildingAO[idx] == 0, heights[idx] <= 0 else { continue }
        buildingAO[idx] = value
        let i = idx % n
        let j = idx / n
        if i > 0, buildingAO[idx - 1] == 0, heights[idx - 1] <= 0 { next.append(Int32(idx - 1)) }
        if i < n - 1, buildingAO[idx + 1] == 0, heights[idx + 1] <= 0 {
          next.append(Int32(idx + 1))
        }
        if j > 0, buildingAO[idx - n] == 0, heights[idx - n] <= 0 { next.append(Int32(idx - n)) }
        if j < n - 1, buildingAO[idx + n] == 0, heights[idx + n] <= 0 {
          next.append(Int32(idx + n))
        }
      }
      frontier = next
    }
  }
  /// 输出一栋建筑：墙体（底高 z-3，避免裙房被去重后塔楼悬空）+ 屋顶三角化。
  /// 超过建筑顶点预算或环无效时返回 false，不计数。
  private func emitBuilding(_ candidate: BuildingCandidate) -> Bool {
    let clean = cleanRing(candidate.ring)
    guard clean.count >= 3 else { return false }
    let center = candidate.center
    let z = elevation(center)
    let top = z + candidate.height
    // seed 严格 < 0.94，确保 int(material) 与 fract(material) 解码精确
    let seed = Double(abs(candidate.key % 937)) / 1000.0
    var local = [Vertex]()
    local.reserveCapacity(clean.count * 9)
    var a = clean[clean.count - 1]
    for b in clean {
      defer { a = b }
      let l = vertex(a, z - 3, 2 + seed)
      let r = vertex(b, z - 3, 2 + seed)
      let u = vertex(a, top, 2 + seed)
      let v = vertex(b, top, 2 + seed)
      local += [l, r, u, u, r, v]
    }
    for tri in Self.roofTriangles(clean, center: center) {
      local.append(vertex(tri.0, top, 1 + seed))
      local.append(vertex(tri.1, top, 1 + seed))
      local.append(vertex(tri.2, top, 1 + seed))
    }
    guard vertices.count + local.count <= 360_000 else { return false }
    vertices += local
    if simd_length(center) < 80 { altitude = max(altitude, top + 25) }
    rasterize(clean, height: candidate.height)
    count += 1
    return true
  }

  // MARK: - 交叉双片简模树（kind >= 20）

  /// 确定性整型空间哈希（基于像元格 (i, j)，零随机抖动），返回 [0, 1)。
  private static func hash01(_ i: Int, _ j: Int) -> Double {
    var x = UInt64(bitPattern: Int64(i)) &+ 0x9E3779B97F4A7C15
    x = (x ^ (UInt64(bitPattern: Int64(j)) &* 0xC2B2AE3D27D4EB4F)) &* 0x165667B19E3779F9
    x ^= x >> 33
    x &*= 0xFF51AFD7ED558CCD
    x ^= x >> 33
    x &*= 0xC4CEB9FE1A85EC53
    x ^= x >> 33
    return Double(x >> 11) / Double(UInt64(1) << 53)
  }
  private func cellDistanceSquared(_ i: Int, _ j: Int) -> Double {
    let x = (Double(i) + 0.5 - 768) * 4
    let y = (Double(j) + 0.5 - 768) * 4
    return x * x + y * y
  }
  /// 树木可用格：不在水体、不在建筑内、不在路面。
  private func treeCellOpen(_ idx: Int) -> Bool {
    landKind[idx] != 255 && heights[idx] <= 0.1 && roadMask[idx] < 40
  }
  /// 半径 2–3 像元内存在主干道/较宽道路像元，用于行道树候选。
  private func hasRoadNearby(_ i: Int, _ j: Int) -> Bool {
    for dy in -3...3 {
      let y = j + dy
      guard y >= 0, y < 1536 else { continue }
      for dx in -3...3 {
        let d2 = dx * dx + dy * dy
        guard d2 >= 4, d2 <= 9 else { continue }
        let x = i + dx
        guard x >= 0, x < 1536 else { continue }
        if roadMask[y * 1536 + x] > 120 { return true }
      }
    }
    return false
  }
  /// 生成一棵树：两个正交竖直片（4 个三角形 = 12 顶点），角点编码 20..23 + seed。
  private func emitTree(_ c: TreeCandidate) -> Bool {
    // 像元中心 + 微小确定性偏移（±1.4m），偏移后重新校验过滤条件
    var x = (Double(c.i) + 0.5 - 768) * 4
    var y = (Double(c.j) + 0.5 - 768) * 4
    x += (Self.hash01(c.i &+ 101, c.j &+ 53) - 0.5) * 2.8
    y += (Self.hash01(c.i &+ 211, c.j &+ 7) - 0.5) * 2.8
    let px = Int(x / 4 + 768)
    let py = Int(y / 4 + 768)
    guard px >= 0, px < 1536, py >= 0, py < 1536 else { return false }
    guard treeCellOpen(py * 1536 + px) else { return false }
    let p = Point2(x, y)
    guard simd_length_squared(p) < 2400 * 2400 else { return false }
    let h = 7 + 7 * Self.hash01(c.i &+ 313, c.j &+ 97)
    let w = 5 + 5 * Self.hash01(c.i &+ 419, c.j &+ 131)
    let hw = w * 0.5
    let theta = Self.hash01(c.i &+ 521, c.j &+ 173) * Double.pi
    let z0 = elevation(p) - 0.4
    let z1 = z0 + h
    let seed = Self.hash01(c.i &+ 613, c.j &+ 199) * 0.936
    let d1 = Point2(cos(theta), sin(theta)) * hw
    let d2 = Point2(-sin(theta), cos(theta)) * hw
    for d in [d1, d2] {
      // BL (0,0) = 20+seed, BR (1,0) = 21+seed, TL (0,1) = 22+seed, TR (1,1) = 23+seed
      let bl = vertex(p - d, z0, 20.0 + seed)
      let br = vertex(p + d, z0, 21.0 + seed)
      let tl = vertex(p - d, z1, 22.0 + seed)
      let tr = vertex(p + d, z1, 23.0 + seed)
      vertices += [bl, br, tl, tl, br, tr]
    }
    return true
  }
  /// 播撒树木：近场（< 1800m）优先，再远场（1800..2400m），上限 3200 棵且不侵占地面顶点预算。
  private func plantTrees() throws {
    let nearLimit = 1800.0
    let farLimit = 2400.0
    let nearSq = nearLimit * nearLimit
    let farSq = farLimit * farLimit
    var planted = 0
    func sorted(_ list: [TreeCandidate]) -> [TreeCandidate] {
      list.sorted { a, b in
        if a.distance != b.distance { return a.distance < b.distance }
        if a.i != b.i { return a.i < b.i }
        return a.j < b.j
      }
    }
    // 近场：公园/林地密植（步长 4 像元 = 16m，阈值 0.36）+ 主干道旁行道树（步长 5）
    var near = [TreeCandidate]()
    near.reserveCapacity(4096)
    for j in stride(from: 0, to: 1536, by: 4) {
      if j % 64 == 0 { try Task.checkCancellation() }
      for i in stride(from: 0, to: 1536, by: 4) {
        let d2 = cellDistanceSquared(i, j)
        guard d2 < nearSq else { continue }
        let idx = j * 1536 + i
        guard landKind[idx] == 70, treeCellOpen(idx) else { continue }
        guard Self.hash01(i &+ 17, j &+ 29) < 0.36 else { continue }
        near.append(TreeCandidate(i: i, j: j, distance: d2))
      }
    }
    for j in stride(from: 0, to: 1536, by: 5) {
      if j % 60 == 0 { try Task.checkCancellation() }
      for i in stride(from: 0, to: 1536, by: 5) {
        let d2 = cellDistanceSquared(i, j)
        guard d2 < nearSq else { continue }
        let idx = j * 1536 + i
        guard landKind[idx] != 70, roadMask[idx] < 35, treeCellOpen(idx) else { continue }
        guard Self.hash01(i &+ 37, j &+ 71) < 0.26 else { continue }
        guard hasRoadNearby(i, j) else { continue }
        near.append(TreeCandidate(i: i, j: j, distance: d2))
      }
    }
    for candidate in sorted(near) {
      if planted >= 3200 || vertices.count + 12 > 398_400 { break }
      if emitTree(candidate) { planted += 1 }
    }
    guard planted < 3200, vertices.count + 12 <= 398_400 else { return }
    // 远场：公园/林地稀疏（步长 6，阈值 0.22）+ 稀疏行道树
    var far = [TreeCandidate]()
    far.reserveCapacity(4096)
    for j in stride(from: 0, to: 1536, by: 6) {
      if j % 60 == 0 { try Task.checkCancellation() }
      for i in stride(from: 0, to: 1536, by: 6) {
        let d2 = cellDistanceSquared(i, j)
        guard d2 >= nearSq, d2 < farSq else { continue }
        let idx = j * 1536 + i
        guard landKind[idx] == 70, treeCellOpen(idx) else { continue }
        guard Self.hash01(i &+ 23, j &+ 41) < 0.22 else { continue }
        far.append(TreeCandidate(i: i, j: j, distance: d2))
      }
    }
    for j in stride(from: 0, to: 1536, by: 5) {
      if j % 60 == 0 { try Task.checkCancellation() }
      for i in stride(from: 0, to: 1536, by: 5) {
        let d2 = cellDistanceSquared(i, j)
        guard d2 >= nearSq, d2 < farSq else { continue }
        let idx = j * 1536 + i
        guard landKind[idx] != 70, roadMask[idx] < 35, treeCellOpen(idx) else { continue }
        guard Self.hash01(i &+ 43, j &+ 89) < 0.18 else { continue }
        guard hasRoadNearby(i, j) else { continue }
        far.append(TreeCandidate(i: i, j: j, distance: d2))
      }
    }
    for candidate in sorted(far) {
      if planted >= 3200 || vertices.count + 12 > 398_400 { break }
      if emitTree(candidate) { planted += 1 }
    }
  }
  func finish(coverage: Int) throws -> LocalMesh {
    // 顶点预算：建筑 ≤ 360_000，树 ≤ 3200×12 = 38_400（合计 ≤ 398_400），地面 98_304，总计 ≤ 496_704
    vertices.reserveCapacity(520_304)
    // 先输出建筑：核心高楼（≥ 40m）优先，其次按距原点由近到远，避免远景挤出近景与天际线
    let ordered = buildings.values.sorted { a, b in
      let tallA = a.height >= 40
      let tallB = b.height >= 40
      if tallA != tallB { return tallA }
      let da = simd_length_squared(a.center)
      let db = simd_length_squared(b.center)
      if da != db { return da < db }
      if a.height != b.height { return a.height > b.height }
      return a.key < b.key
    }
    for (index, candidate) in ordered.enumerated() {
      if index % 64 == 0 { try Task.checkCancellation() }
      _ = emitBuilding(candidate)
    }
    buildings.removeAll()
    // 建筑接触阴影向外 3 像素衰减（写入 buildingAO，供地表 1 - 0.58 * detailMap.b 使用）
    bloomContactShadow()

    // 打包 land 与 detail 四通道：
    // detail R = 道路宽掩码；G = 主干道标线/路灯（保留，绝不清零）；B = 建筑 AO；A = 水体掩码
    let palette: [[UInt8]] = [
      [119, 130, 102], [42, 84, 92], [162, 152, 140], [151, 159, 82], [66, 113, 68],
    ]
    var land = [UInt8](repeating: 0, count: 1536 * 1536 * 4)
    var detail = [UInt8](repeating: 0, count: 1536 * 1536 * 4)
    for j in 0..<1536 {
      if j % 32 == 0 { try Task.checkCancellation() }
      let row = j * 1536
      for i in 0..<1536 {
        let idx = row + i
        let k = idx * 4
        let kind = landKind[idx]
        let road = roadMask[idx]
        let m = kind == 255 ? 1 : kind == 145 ? 2 : kind == 30 ? 3 : kind == 70 ? 4 : 0
        let color = palette[m]
        land[k] = color[0]
        land[k + 1] = color[1]
        land[k + 2] = color[2]
        land[k + 3] = UInt8(m) + (road > 80 ? 8 : 0)
        detail[k] = road
        detail[k + 1] = markingMask[idx]
        detail[k + 2] = buildingAO[idx]
        detail[k + 3] = m == 1 ? 255 : 0
      }
    }
    // 树木放在地面之前生成，预算是 398_400；地面随后补 128×128×6 = 98_304 个顶点
    try plantTrees()
    func ground(_ i: Int, _ j: Int) -> Vertex {
      let p = Point2(Double(i) * 64, Double(j) * 64)
      return vertex(p, elevation(p), 0)
    }
    for y in -64..<64 {
      for x in -64..<64 {
        let a = ground(x, y)
        let b = ground(x + 1, y)
        let c = ground(x, y + 1)
        let d = ground(x + 1, y + 1)
        vertices += [a, b, c, c, b, d]
      }
    }
    return LocalMesh(
      vertices: vertices, land: land, surface: detail, heights: heights, altitude: Float(altitude),
      count: count, coverage: coverage, elevationAvailable: grid != nil)
  }
}

/// 单张矢量瓦片的磁盘缓存：Caches/OpenFreeMap/v1，TTL 7 天，容量 40MB 触发淘汰至 32MB。
/// 仅缓存单张瓦片 HTTP 200 非空响应（≤ 6MB）；/planet 目录仍走 UserDefaults 1 小时缓存。
private actor TileDiskCache {
  static let shared = TileDiskCache()
  private let folder: URL?
  private let lifetime: TimeInterval = 7 * 86_400
  private let hardLimit = 40 * 1024 * 1024
  private let softLimit = 32 * 1024 * 1024
  private let byteLimit = 6_000_000

  init() {
    let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
      .appendingPathComponent("OpenFreeMap/v1", isDirectory: true)
    folder = base
    if let base {
      try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }
  }
  /// 稳定确定性文件名：双通道 64 位 FNV-1a 拼成 128 位十六进制，仅含 ASCII 字母数字下划线。
  private static func fileName(x: Int, y: Int) -> String {
    let text = "14/\(x)/\(y)"
    var a: UInt64 = 0xcbf29ce484222325
    var b: UInt64 = 0x6c62272e07bb0142
    for byte in text.utf8 {
      a ^= UInt64(byte)
      a &*= 0x100000001b3
      b ^= UInt64(byte)
      b &*= 0x100000001b3
      b ^= b >> 32
    }
    return "14_\(x)_\(y)_\(String(a, radix: 16))\(String(b, radix: 16))"
  }
  func read(x: Int, y: Int) -> Data? {
    guard let folder else { return nil }
    let url = folder.appendingPathComponent(Self.fileName(x: x, y: y))
    guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
      let modified = values.contentModificationDate
    else { return nil }
    if Date().timeIntervalSince(modified) > lifetime {
      try? FileManager.default.removeItem(at: url)
      return nil
    }
    guard let size = values.fileSize, size > 0, size <= byteLimit else { return nil }
    return try? Data(contentsOf: url)
  }
  func write(_ data: Data, x: Int, y: Int) {
    guard let folder, !data.isEmpty, data.count <= byteLimit else { return }
    let fm = FileManager.default
    let url = folder.appendingPathComponent(Self.fileName(x: x, y: y))
    do {
      try fm.createDirectory(at: folder, withIntermediateDirectories: true)
      try data.write(to: url, options: .atomic)
    } catch { return }
    prune(folder: folder)
  }
  /// 仅在总量超过 40MB 时按修改时间从旧到新淘汰到 ≤ 32MB，避免每次写入反复小步淘汰。
  private func prune(folder: URL) {
    let fm = FileManager.default
    guard
      let urls = try? fm.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
        options: [.skipsHiddenFiles])
    else { return }
    let now = Date()
    var entries = [(url: URL, date: Date, size: Int)]()
    var total = 0
    for url in urls {
      guard
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
        let date = values.contentModificationDate, let size = values.fileSize
      else { continue }
      if now.timeIntervalSince(date) > lifetime {
        try? fm.removeItem(at: url)
        continue
      }
      entries.append((url, date, size))
      total += size
    }
    guard total > hardLimit else { return }
    entries.sort { $0.date < $1.date }
    for entry in entries where total > softLimit {
      do {
        try fm.removeItem(at: entry.url)
        total -= entry.size
      } catch { continue }
    }
  }
}

private actor LocalSource {
  static let shared = LocalSource()
  // 最多 2 个最近地点的 LRU 内存缓存（将最坏常驻内存降至约 70MB，依赖 40MB 7 天磁盘缓存托底）；TTL 15 分钟，命中后移至队尾
  private var recent: [(point: Point2, time: Date, mesh: LocalMesh)] = []
  private struct Catalog: Decodable { let tiles: [String] }
  private static let session: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.httpMaximumConnectionsPerHost = 4
    config.timeoutIntervalForResource = 32
    config.urlCache = URLCache(memoryCapacity: 24 * 1024 * 1024, diskCapacity: 0)
    return URLSession(configuration: config)
  }()
  private static func fetch(_ address: String) async throws -> Data {
    guard let url = URL(string: address), url.scheme == "https", url.host == "tiles.openfreemap.org"
    else { throw GeoFailure.invalid }
    var request = URLRequest(url: url, timeoutInterval: 16)
    request.setValue("gzip", forHTTPHeaderField: "Accept-Encoding")
    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await session.data(for: request)
    } catch let error as URLError where error.code == .timedOut && url.lastPathComponent == "planet"
    {
      try Task.checkCancellation()
      (data, response) = try await session.data(for: request)
    }
    guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 6_000_000 else {
      throw GeoFailure.unavailable
    }
    return data
  }
  func load(_ point: Point2) async throws -> LocalMesh {
    let now = Date()
    recent.removeAll { now.timeIntervalSince($0.time) >= 900 }
    if let hit = recent.firstIndex(where: { $0.point == point }) {
      let entry = recent.remove(at: hit)
      recent.append(entry)
      return entry.mesh
    }
    guard abs(point.x) < 85, abs(point.y) <= 180 else { throw GeoFailure.invalid }
    let base = try await tileTemplate()
    let radians = point.x * .pi / 180
    let center = Point2((point.y + 180) / 360 * 16384, (1 - asinh(tan(radians)) / .pi) * 8192)
    let unit = 40075016.69 * cos(radians) / 16384
    async let elevation = try? ElevationGridService.shared.fetch(
      latitude: point.x, longitude: point.y, now: Date())
    var maps = [Int: Data]()
    try await withThrowingTaskGroup(of: (Int, Data?).self) { group in
      for i in -1...1 {
        for j in -1...1 {
          let x = (Int(center.x) + i + 16384) % 16384
          let y = Int(center.y) + j
          let link = base.replacingOccurrences(of: "{z}", with: "14").replacingOccurrences(
            of: "{x}", with: String(x)
          ).replacingOccurrences(of: "{y}", with: String(y))
          group.addTask {
            // 先读磁盘缓存；未命中再请求网络并回写（仅 HTTP 200 非空且 ≤ 6MB 的单张瓦片）
            if let cached = await TileDiskCache.shared.read(x: x, y: y) {
              return (i + 10 * j, cached as Data?)
            }
            let data = try? await Self.fetch(link)
            if let data, !data.isEmpty, data.count <= 6_000_000 {
              await TileDiskCache.shared.write(data, x: x, y: y)
            }
            return (i + 10 * j, data)
          }
        }
      }
      for try await (key, data) in group { maps[key] = data }
    }
    try Task.checkCancellation()
    guard maps[0] != nil else { throw GeoFailure.unavailable }
    let builder = LocalBuilder(grid: await elevation)
    var coverage = 0
    for j in [0, -1, 1] {
      for i in [0, -1, 1] {
        try Task.checkCancellation()
        guard let data = maps[i + 10 * j] else { continue }
        let origin = Point2(floor(center.x) + Double(i), floor(center.y) + Double(j))
        try TileBytes.decode(
          data, origin: (origin - center) * unit, span: unit, paint: builder.surface)
        coverage += 1
      }
    }
    let output = try builder.finish(coverage: coverage)
    try Task.checkCancellation()
    if coverage == 9 && output.elevationAvailable {
      recent.removeAll { $0.point == point }
      recent.append((point, Date(), output))
      if recent.count > 2 { recent.removeFirst(recent.count - 2) }
    }
    return output
  }
  private func tileTemplate() async throws -> String {
    let key = "zs.weather.openfreemap.template"
    if let saved = UserDefaults.standard.string(forKey: key),
      Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey: key + ".time") < 3600
    {
      return saved
    }
    do {
      let catalog = try await Self.fetch("https://tiles.openfreemap.org/planet")
      guard let base = try JSONDecoder().decode(Catalog.self, from: catalog).tiles.first,
        base.hasPrefix("https://tiles.openfreemap.org/planet/"), base.contains("{x}"),
        base.contains("{y}"), base.contains("{z}")
      else { throw GeoFailure.invalid }
      UserDefaults.standard.set(base, forKey: key)
      UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: key + ".time")
      return base
    } catch {
      try Task.checkCancellation()
      if let saved = UserDefaults.standard.string(forKey: key) { return saved }
      throw error
    }
  }
}
struct LocalLandscape: View {
  let site: TerrainSite
  let weather: AtmosphereVisualState
  @State private var model: LocalMesh?
  @State private var failed = false
  @State private var revealed = false
  @State private var settled = false
  @AppStorage("zs.weather.stillScene") private var stillScene = false
  @Environment(\.scenePhase) private var phase
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.homeRenderPolicy) private var homePolicy

  var body: some View {
    ZStack {
      if failed {
        AerialWeatherLayer(site: site, state: weather, style: .satellite)
      } else if let model {
        // 淡入完成前保留电影级分层场景做交叉过渡，完整显示后（约 0.3s）卸载以释放 GPU
        if !settled {
          CinematicLayeredScene(site: site, state: weather, style: .satellite)
        }
        LiveSurface(
          model: model, weather: weather, active: phase == .active && !reduce && !stillScene,
          homePolicy: homePolicy
        ) {
          failed = true
        }
        .opacity(reduce || revealed ? 1 : 0)
      } else {
        CinematicLayeredScene(site: site, state: weather, style: .satellite)
      }
      if homePolicy == nil {
        statusBadge
      }
    }
    .task {
      failed = false
      revealed = false
      settled = false
      do {
        let loaded = try await LocalSource.shared.load(Point2(site.latitude, site.longitude))
        try Task.checkCancellation()
        model = loaded
        if reduce {
          // 减少动态效果：直接显示，不做淡入动画
          revealed = true
          settled = true
        } else {
          // 先让 LiveSurface 以 0 透明度完成首次挂载，再触发 0.28s 柔和淡入
          try? await Task.sleep(nanoseconds: 20_000_000)
          guard !Task.isCancelled else { return }
          withAnimation(.easeOut(duration: 0.28)) { revealed = true }
          try? await Task.sleep(nanoseconds: 300_000_000)
          guard !Task.isCancelled else { return }
          settled = true
        }
      } catch {
        if !Task.isCancelled {
          failed = true
          settled = true
        }
      }
    }
  }
  private var statusBadge: some View {
    Text(status)
      .font(.system(size: 9, weight: .regular))
      .foregroundStyle(.white.opacity(0.55))
      .lineLimit(1)
      .minimumScaleFactor(0.75)
      .multilineTextAlignment(.center)
      .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
      .accessibilityIdentifier("landscape.status")
      .padding(.horizontal, 12)
      .frame(maxHeight: .infinity, alignment: .bottom)
      // 全屏 PureWeatherSceneView 底部有 bottomTimeline + engineControlBar：
      // safeArea 内总高约 190pt，加底部安全区约 34pt ≈ 224pt；原 10pt 会被遮挡，
      // 上移至 228pt 可清晰显示在时间轴与引擎切换条上方。
      .padding(.bottom, 228)
  }
  private var status: String {
    if failed { return "街区数据不可用 · 尝试载入卫星地图" }
    guard let model else { return "加载周边地形与街区…" }
    let quality = model.coverage < 9 || !model.elevationAvailable ? "部分数据" : "示意"
    return "© OpenStreetMap · OpenMapTiles · OpenFreeMap · \(quality) \(model.count)"
  }
}

private final class LandscapeCanvas: MTKView {
  override func layoutSubviews() {
    super.layoutSubviews()
    let w = bounds.width
    let h = bounds.height
    guard w > 0, h > 0 else { return }
    let scale = min(2, 1280 / max(w, h))
    let pixels = CGSize(width: max(1, (w * scale).rounded()), height: max(1, (h * scale).rounded()))
    if drawableSize != pixels {
      drawableSize = pixels
      if isPaused { setNeedsDisplay() }
    }
  }
}

private struct LiveSurface: UIViewRepresentable {
  let model: LocalMesh
  let weather: AtmosphereVisualState
  let active: Bool
  let homePolicy: HomeRenderPolicy?
  let failed: () -> Void
  func makeCoordinator() -> LivePainter { LivePainter() }
  func makeUIView(context: Context) -> MTKView {
    let view = LandscapeCanvas(frame: .zero, device: MTLCreateSystemDefaultDevice())
    view.colorPixelFormat = .bgra8Unorm
    view.depthStencilPixelFormat = .depth32Float
    view.preferredFramesPerSecond = homePolicy == nil ? 20 : 15
    view.framebufferOnly = false
    view.autoResizeDrawable = false
    view.enableSetNeedsDisplay = true
    view.isPaused = true
    do { try context.coordinator.setup(view, model) } catch {
      DispatchQueue.main.async { failed() }
    }
    view.delegate = context.coordinator
    return view
  }
  func updateUIView(_ v: MTKView, context: Context) {
    context.coordinator.state = weather
    v.isPaused = !active || ProcessInfo.processInfo.isLowPowerModeEnabled || homePolicy?.fps == 0
    v.enableSetNeedsDisplay = v.isPaused
    if v.isPaused && homePolicy?.scrolling != true { v.setNeedsDisplay() }
  }
  static func dismantleUIView(_ view: MTKView, coordinator: LivePainter) {
    view.isPaused = true
    view.delegate = nil
  }
}
private final class LivePainter: NSObject, MTKViewDelegate {
  var state = AtmosphereVisualState()
  private var queue: MTLCommandQueue?
  private var skyP, landP: MTLRenderPipelineState?
  private var depth: MTLDepthStencilState?
  private var mesh: MTLBuffer?
  private var zones, details, heights, sky: MTLTexture?
  private var count = 0
  private var altitude: Float = 95
  private let start = CACurrentMediaTime()
  private let gate = DispatchSemaphore(value: 2)
  /// 复用的天空渲染通道描述符，避免每帧 draw 新建分配（每帧仅更新目标纹理）。
  private let skyPass: MTLRenderPassDescriptor = {
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
    return pass
  }()
  func setup(_ view: MTKView, _ model: LocalMesh) throws {
    guard let d = view.device, let lib = d.makeDefaultLibrary() else {
      throw GeoFailure.unavailable
    }
    func pipeline(_ v: String, _ f: String, _ ground: Bool) throws -> MTLRenderPipelineState {
      let p = MTLRenderPipelineDescriptor()
      p.vertexFunction = lib.makeFunction(name: v)
      p.fragmentFunction = lib.makeFunction(name: f)
      p.colorAttachments[0].pixelFormat = .bgra8Unorm
      if ground { p.depthAttachmentPixelFormat = .depth32Float }
      return try d.makeRenderPipelineState(descriptor: p)
    }
    queue = d.makeCommandQueue()
    skyP = try pipeline("atmosphereVertex", "localSky", false)
    landP = try pipeline("lowVertex", "lowFragment", true)
    let dd = MTLDepthStencilDescriptor()
    dd.depthCompareFunction = .less
    dd.isDepthWriteEnabled = true
    depth = d.makeDepthStencilState(descriptor: dd)
    mesh = model.vertices.withUnsafeBytes { buf in
      guard let ptr = buf.baseAddress else { return nil as MTLBuffer? }
      return d.makeBuffer(bytes: ptr, length: buf.count)
    }
    func tex<T>(_ array: [T], _ format: MTLPixelFormat) -> MTLTexture? {
      guard
        let t = d.makeTexture(
          descriptor: .texture2DDescriptor(
            pixelFormat: format, width: 1536, height: 1536, mipmapped: false))
      else { return nil }
      // RGBA8 打包数组（land / detail）每像素 4 字节；r32Float（heights）每个 Float 像素 4 字节。
      // 两种格式行跨距均应为 1536 * 4 = 6144，与 MTLTexture 替换区域严格匹配。
      let pixelStride = format == .r32Float ? MemoryLayout<T>.stride : 4
      let bytesPerRow = 1536 * pixelStride
      guard bytesPerRow == 6144 else { return nil }
      array.withUnsafeBytes { buf in
        guard buf.count >= bytesPerRow * 1536, let ptr = buf.baseAddress else { return }
        t.replace(
          region: MTLRegionMake2D(0, 0, 1536, 1536), mipmapLevel: 0, withBytes: ptr,
          bytesPerRow: bytesPerRow)
      }
      return t
    }
    zones = tex(model.land, .rgba8Unorm)
    details = tex(model.surface, .rgba8Unorm)
    heights = tex(model.heights, .r32Float)
    altitude = model.altitude
    guard mesh != nil, zones != nil, details != nil, heights != nil, depth != nil, queue != nil
    else { throw GeoFailure.unavailable }
    count = model.vertices.count
  }
  func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { sky = nil }
  func draw(in view: MTKView) {
    guard count > 0, let d = view.device, let skyP, let landP, let mesh, let depth, let queue,
      let zones, let heights, let details, gate.wait(timeout: .now()) == .success
    else { return }
    var submitted = false
    defer { if !submitted { gate.signal() } }
    guard let frame = view.currentDrawable, let pass = view.currentRenderPassDescriptor,
      let cmd = queue.makeCommandBuffer()
    else { return }
    if sky?.width != frame.texture.width || sky?.height != frame.texture.height {
      let desc = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm, width: frame.texture.width, height: frame.texture.height,
        mipmapped: false)
      desc.usage = [.renderTarget, .shaderRead]
      desc.storageMode = .private
      sky = d.makeTexture(descriptor: desc)
    }
    guard let sky else { return }
    let elapsed = Float(CACurrentMediaTime() - start)
    let pitch = Float(min(27, max(-8, 10 - state.cameraPitchOffsetDegrees - state.pitch * 4)))
    let yaw = Float(state.cameraYawOffsetDegrees + state.roll * 5)
    var u = AtmosphereUniforms()
    u.viewportTime = SIMD4(Float(sky.width), Float(sky.height), elapsed, 0)
    u.sun = SIMD4(
      Float(state.solarAltitudeDegrees), Float(state.solarAzimuthDegrees) - yaw,
      0.5 - 0.86 * tan(pitch * .pi / 180), 0)
    u.moon = SIMD4(
      Float(state.moonAltitudeDegrees), Float(state.moonAzimuthDegrees) - yaw,
      Float(state.moonPhaseAngle), Float(state.moonIllumination))
    u.weather = SIMD4(
      Float(state.cloudCover), Float(state.rainIntensity), Float(state.snowIntensity),
      state.thunderstorm ? 1 : 0)
    u.wind = SIMD4(
      Float(state.windSpeed), Float(state.windDirectionDegrees * .pi / 180),
      Float(state.visibilityMeters ?? 22000), Float(state.aqi ?? 0))
    u.motion = SIMD4(0, 0, state.isDay ? 1 : 0, Float(state.lightningFlash))
    u.ridge0 = SIMD4(altitude, yaw, pitch, Float(state.solarAzimuthDegrees))
    skyPass.colorAttachments[0].texture = sky
    guard let a = cmd.makeRenderCommandEncoder(descriptor: skyPass) else { return }
    let size = MemoryLayout<AtmosphereUniforms>.stride
    a.setRenderPipelineState(skyP)
    a.setFragmentBytes(&u, length: size, index: 0)
    a.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    a.endEncoding()
    guard let blit = cmd.makeBlitCommandEncoder() else { return }
    blit.copy(from: sky, to: frame.texture)
    blit.endEncoding()
    pass.colorAttachments[0].loadAction = .load
    guard let b = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
    b.setRenderPipelineState(landP)
    b.setDepthStencilState(depth)
    b.setVertexBuffer(mesh, offset: 0, index: 1)
    b.setVertexBytes(&u, length: size, index: 0)
    b.setFragmentBytes(&u, length: size, index: 0)
    b.setFragmentTexture(zones, index: 0)
    b.setFragmentTexture(heights, index: 1)
    b.setFragmentTexture(sky, index: 2)
    b.setFragmentTexture(details, index: 3)
    b.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: count)
    b.endEncoding()
    cmd.addCompletedHandler { [gate] _ in gate.signal() }
    cmd.present(frame)
    submitted = true
    cmd.commit()
  }
}
