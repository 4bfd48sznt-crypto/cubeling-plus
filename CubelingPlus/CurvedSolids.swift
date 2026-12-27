import Foundation

// MARK: - 曲面几何体（圆柱/球/圆台/圆环/空心管道）
//
// 考公截面题常见曲面体，与方块对象同级：可选中、锁定、旋转/翻转/平移、
// 改色、删除、复制、持久化、撤销重做，并参与自由截面。
// 局部坐标约定：几何中心为原点，轴线沿 Y（圆环的环面在 XZ 平面、轴沿 Y），
// 与 SceneKit 原生几何（SCNCylinder/SCNSphere/SCNCone/SCNTorus）一致；
// 空心管道用 SCNTube（外壁+内壁+两端环面，真实空心）。

enum CurvedKind: String, Codable, CaseIterable, Identifiable {
    case cylinder = "圆柱"
    case sphere = "球体"
    case frustum = "圆台"
    case torus = "圆环"
    case pipe = "空心管道"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .cylinder: return "cylinder.fill"
        case .sphere: return "circle.fill"
        case .frustum: return "cone.fill"
        case .torus: return "torus"
        case .pipe: return "circle.dashed"
        }
    }
    var note: String {
        switch self {
        case .cylinder: return "截面：圆/椭圆/矩形"
        case .sphere: return "截面恒为圆"
        case .frustum: return "上下底半径不同"
        case .torus: return "截面可为双圆/环形"
        case .pipe: return "真实空心，可见内壁"
        }
    }
}

/// 曲面体参数。字段含义随 kind 而定：
/// - cylinder: radius=底面半径, height=高
/// - sphere:   radius=半径（height 忽略，恒为直径）
/// - frustum:  radius=下底半径, secondaryRadius=上底半径, height=高
/// - torus:    radius=环半径(中心圆), secondaryRadius=管半径（height 忽略）
/// - pipe:     radius=外半径, secondaryRadius=内半径, height=管长
struct CurvedSpec: Codable, Equatable {
    var kind: CurvedKind
    var radius: Double
    var secondaryRadius: Double
    var height: Double

    static func defaults(for kind: CurvedKind) -> CurvedSpec {
        switch kind {
        case .cylinder: return CurvedSpec(kind: kind, radius: 1.5, secondaryRadius: 1.5, height: 3)
        case .sphere: return CurvedSpec(kind: kind, radius: 1.6, secondaryRadius: 0, height: 3.2)
        case .frustum: return CurvedSpec(kind: kind, radius: 1.8, secondaryRadius: 0.9, height: 2.6)
        case .torus: return CurvedSpec(kind: kind, radius: 1.7, secondaryRadius: 0.55, height: 1.1)
        case .pipe: return CurvedSpec(kind: kind, radius: 1.4, secondaryRadius: 0.85, height: 3.2)
        }
    }

    /// 参数钳制到合理范围，保证几何不退化（内半径<外半径、管半径<环半径等）
    var clamped: CurvedSpec {
        var s = self
        s.radius = min(3.2, max(0.4, s.radius))
        s.height = min(6, max(0.6, s.height))
        switch kind {
        case .frustum:
            s.secondaryRadius = min(3.2, max(0.15, s.secondaryRadius))
        case .torus:
            s.secondaryRadius = min(s.radius - 0.15, max(0.2, s.secondaryRadius))
            s.height = s.secondaryRadius * 2
        case .pipe:
            s.secondaryRadius = min(s.radius - 0.18, max(0.2, s.secondaryRadius))
        case .sphere:
            s.height = s.radius * 2
            s.secondaryRadius = 0
        case .cylinder:
            s.secondaryRadius = s.radius
        }
        return s
    }

    /// 局部中心距底面的高度（对象锚点 y，使其初始落在底板上）
    var anchorHeight: Double {
        switch kind {
        case .sphere: return radius
        case .torus: return secondaryRadius
        case .cylinder, .frustum, .pipe: return height / 2
        }
    }
    /// 包围球半径（重叠估算/截面采样范围）
    var boundingRadius: Double {
        switch kind {
        case .sphere: return radius
        case .torus: return radius + secondaryRadius
        case .cylinder, .pipe:
            return sqrt(radius * radius + height * height / 4)
        case .frustum:
            let r = max(radius, secondaryRadius)
            return sqrt(r * r + height * height / 4)
        }
    }
    var dimensionText: String {
        switch kind {
        case .cylinder:
            return String(format: "半径 %.1f · 高 %.1f", radius, height)
        case .sphere:
            return String(format: "半径 %.1f", radius)
        case .frustum:
            return String(format: "下底 %.1f · 上底 %.1f · 高 %.1f", radius, secondaryRadius, height)
        case .torus:
            return String(format: "环半径 %.1f · 管半径 %.1f", radius, secondaryRadius)
        case .pipe:
            return String(format: "外径 %.1f · 内径 %.1f · 长 %.1f", radius, secondaryRadius, height)
        }
    }
}

// MARK: - 曲面体截面数学
//
// 分类用解析支撑函数（平面法向在实体上的投影极值）精确判定整侧/被切；
// 截面填充 v7 起为解析光滑轮廓（见 sectionMesh）：球真圆、回转体
// 二次曲线边界、圆环等值线追踪，禁止阶梯状采样填充上屏。

enum CurvedSectionMath {

    /// 平面法向（局部坐标，单位向量）在实体上的投影最大值（支撑函数）
    private static func supportMax(spec: CurvedSpec, n: Vec3) -> Double {
        let rho = sqrt(n.x * n.x + n.z * n.z) // 法向水平分量模
        switch spec.kind {
        case .sphere:
            return spec.radius
        case .cylinder, .pipe:
            return spec.height / 2 * abs(n.y) + spec.radius * rho
        case .frustum:
            let bottom = -spec.height / 2 * n.y + spec.radius * rho
            let top = spec.height / 2 * n.y + spec.secondaryRadius * rho
            return max(bottom, top)
        case .torus:
            return spec.radius * rho + spec.secondaryRadius
        }
    }

    /// 截面分类：center 为几何中心世界坐标，rotation 为对象旋转
    static func classify(spec: CurvedSpec, center: Vec3, rotation: Mat3, plane: Plane) -> SectionClass {
        let dist = plane.signedDistance(to: center)
        let nLocal = rotation.applyTranspose(plane.normal)
        let maxProj = supportMax(spec: spec, n: nLocal)
        let minProj = -supportMax(spec: spec, n: -nLocal)
        // 实体点有符号距离 = dist + nLocal·q，投影区间 [minProj, maxProj]：
        // 全部 >0 为前方（挡截面），全部 <0 为后方（保留侧），与方块分类一致
        if dist + minProj > 1e-9 { return .front }
        if dist + maxProj < -1e-9 { return .behind }
        return .cut
    }

    /// 解析点-实体包含测试（局部坐标，中心为原点）
    static func contains(spec: CurvedSpec, local p: Vec3) -> Bool {
        let radial = sqrt(p.x * p.x + p.z * p.z)
        switch spec.kind {
        case .sphere:
            return p.length <= spec.radius
        case .cylinder:
            return radial <= spec.radius && abs(p.y) <= spec.height / 2
        case .frustum:
            guard abs(p.y) <= spec.height / 2 else { return false }
            let t = (p.y + spec.height / 2) / spec.height
            let rAtY = spec.radius + (spec.secondaryRadius - spec.radius) * t
            return radial <= rAtY
        case .torus:
            let d = radial - spec.radius
            return d * d + p.y * p.y <= spec.secondaryRadius * spec.secondaryRadius
        case .pipe:
            return radial >= spec.secondaryRadius && radial <= spec.radius
                && abs(p.y) <= spec.height / 2
        }
    }

    // MARK: 解析光滑截面（v7，替代网格采样条带填充）
    //
    // 旧版在截面平面内 0.05 格距采样、行合并成四边形条带，圆的边缘
    // 是阶梯锯齿（少爷真机反馈「像微积分切片」）。v7 改为解析轮廓：
    // - 球：真圆（圆心=球心在平面上的投影，半径 sqrt(R²-d²)），
    //   128 段扇形三角化，白描边为光滑圆环线。
    // - 圆柱/圆台/管道（回转体）：取平面内坐标 (s,t)，s 沿轴向投影
    //   方向、t 垂直于轴平面。由对称性截面关于 t=0 对称，边界
    //   t=±sqrt(g(s))，g(s)=r(y(s))²-x(s)² 为 s 的二次函数，
    //   解析求根得 s 区间，Chebyshev 节点采样边界（端点加密），
    //   圆/椭圆/矩形/梯形/斜切曲线全部光滑；管道内壁同法得内轮廓
    //   作为孔（环形面/双矩形由此而来，内轮廓恒在外轮廓内）。
    // - 圆环：隐式函数 f(s,t)=(sqrt(x²+t²)-R)²+y²-a² 的等值线
    //   marching squares 追踪（边上线性插值定位交点，非阶梯），
    //   Chaikin 平滑 + 简化后耳切三角化；双圆/环形/单区域均可。
    // 通用三角化：凸轮廓扇形、单孔凸环带状条带、其余耳切（含孔桥接）。
    // coarse=true（拖动中）边界段数减半、圆环网格减半，松手恢复精细。

    private struct Pt2: Equatable {
        var x: Double
        var y: Double
        static func - (a: Pt2, b: Pt2) -> Pt2 { Pt2(x: a.x - b.x, y: a.y - b.y) }
        static func + (a: Pt2, b: Pt2) -> Pt2 { Pt2(x: a.x + b.x, y: a.y + b.y) }
        static func * (a: Pt2, s: Double) -> Pt2 { Pt2(x: a.x * s, y: a.y * s) }
        func cross(_ b: Pt2) -> Double { x * b.y - y * b.x }
        func dot(_ b: Pt2) -> Double { x * b.x + y * b.y }
        var length: Double { sqrt(dot(self)) }
    }

    /// 截面三角网格与边界线段（世界坐标）。triangles 每组 3 点。
    static func sectionMesh(spec: CurvedSpec, center: Vec3, rotation: Mat3, plane: Plane,
                            coarse: Bool = false)
        -> (triangles: [[Vec3]], boundary: [(Vec3, Vec3)])
    {
        let nLocal = rotation.applyTranspose(plane.normal)
        let dLocal = plane.d - plane.normal.dot(center) // nLocal·q = dLocal
        let maxProj = supportMax(spec: spec, n: nLocal)
        let minProj = -supportMax(spec: spec, n: -nLocal)
        guard dLocal >= minProj - 1e-9, dLocal <= maxProj + 1e-9 else { return ([], []) }
        let segments = coarse ? 64 : 128

        // 平面内二维坐标 -> 局部三维点 的映射（随 kind 建基）
        let toLocal: (Pt2) -> Vec3
        var loops: [[Pt2]] = []

        if spec.kind == .sphere {
            let r2 = spec.radius * spec.radius - dLocal * dLocal
            guard r2 > 1e-10 else { return ([], []) }
            let r = sqrt(r2)
            let ref = abs(nLocal.y) < 0.9 ? Vec3.unitY : Vec3.unitX
            let u = nLocal.cross(ref).normalized
            let v = nLocal.cross(u).normalized
            let origin = nLocal * dLocal
            toLocal = { p in origin + u * p.x + v * p.y }
            loops = [(0..<segments).map { i in
                let a = Double(i) / Double(segments) * 2 * Double.pi
                return Pt2(x: cos(a) * r, y: sin(a) * r)
            }]
        } else {
            // 回转体/圆环共用基：h 为法向水平方向，e1 在轴平面内，
            // e2 垂直轴平面；点 = d·n + s·e1 + t·e2，
            // 径向坐标 x(s)=d·rho-s·ny，轴向 y(s)=d·ny+s·rho。
            let rho = sqrt(nLocal.x * nLocal.x + nLocal.z * nLocal.z)
            let h = rho > 1e-9 ? Vec3(nLocal.x / rho, 0, nLocal.z / rho) : Vec3.unitX
            let e1 = h * (-nLocal.y) + Vec3.unitY * rho
            let e2 = Vec3(-h.z, 0, h.x) // = n × e1，保证 (s,t) 逆时针法向为 +n
            let origin = nLocal * dLocal
            toLocal = { p in origin + e1 * p.x + e2 * p.y }
            func xOf(_ s: Double) -> Double { dLocal * rho - s * nLocal.y }
            func yOf(_ s: Double) -> Double { dLocal * nLocal.y + s * rho }

            switch spec.kind {
            case .cylinder, .frustum, .pipe:
                let rb = spec.radius
                let rt = spec.kind == .frustum ? spec.secondaryRadius : spec.radius
                loops = revolutionLoops(radiusBottom: rb, radiusTop: rt,
                                        height: spec.height, rho: rho, ny: nLocal.y,
                                        d: dLocal, segments: segments,
                                        xOf: xOf, yOf: yOf)
                if spec.kind == .pipe {
                    // 内壁轮廓作为孔（恒在外轮廓之内）
                    let inner = revolutionLoops(radiusBottom: spec.secondaryRadius,
                                                radiusTop: spec.secondaryRadius,
                                                height: spec.height, rho: rho, ny: nLocal.y,
                                                d: dLocal, segments: segments,
                                                xOf: xOf, yOf: yOf)
                    loops += inner
                }
            case .torus:
                let bound = spec.boundingRadius
                let grid = coarse ? 80 : 160
                loops = contourLoops(bound: bound, grid: grid) { s, t in
                    let x = xOf(s), y = yOf(s)
                    let radial = sqrt(x * x + t * t) - spec.radius
                    return radial * radial + y * y
                        - spec.secondaryRadius * spec.secondaryRadius
                }
            case .sphere:
                break // 已在上方处理
            }
        }

        // 清理退化轮廓
        loops = loops.map { dedupe($0) }.filter { $0.count >= 3 && abs(signedArea($0)) > 1e-9 }
        guard !loops.isEmpty else { return ([], []) }

        func world(_ p: Pt2) -> Vec3 { center + rotation.apply(toLocal(p)) }
        let triangles2D = triangulate(loops: loops, segments: segments)
        let triangles = triangles2D.map { tri in tri.map(world) }
        var boundary: [(Vec3, Vec3)] = []
        for loop in loops {
            for i in 0..<loop.count {
                boundary.append((world(loop[i]), world(loop[(i + 1) % loop.count])))
            }
        }
        return (triangles, boundary)
    }

    /// 回转体截面轮廓：t=±sqrt(g(s))，g 为二次函数，解析求 s 区间。
    private static func revolutionLoops(radiusBottom rb: Double, radiusTop rt: Double,
                                        height: Double, rho: Double, ny: Double,
                                        d: Double, segments: Int,
                                        xOf: (Double) -> Double,
                                        yOf: (Double) -> Double) -> [[Pt2]] {
        // r(y) = alpha + beta·y
        let beta = (rt - rb) / height
        let alpha = (rb + rt) / 2
        // g(s) = (alpha+beta·y(s))² - x(s)² = A s² + B s + C
        let y0 = d * ny, x0 = d * rho
        let r0 = alpha + beta * y0
        let a = (beta * rho) * (beta * rho) - ny * ny
        let b = 2 * (r0 * beta * rho + x0 * ny)
        let c = r0 * r0 - x0 * x0
        func g(_ s: Double) -> Double { a * s * s + b * s + c }

        // s 区间：轴向 y(s) ∈ [-h/2, h/2]
        var sLo = -1e9, sHi = 1e9
        if rho > 1e-9 {
            sLo = (-height / 2 - y0) / rho
            sHi = (height / 2 - y0) / rho
        } else {
            guard abs(y0) <= height / 2 + 1e-9 else { return [] }
        }
        // 与 g(s) >= 0 的区间求交（二次不等式至多两段）
        var intervals: [(Double, Double)] = []
        if abs(a) < 1e-12 {
            if abs(b) < 1e-12 {
                if c >= 0 { intervals = [(sLo, sHi)] }
            } else {
                let root = -c / b
                intervals = b > 0 ? [(max(sLo, root), sHi)] : [(sLo, min(sHi, root))]
            }
        } else {
            let disc = b * b - 4 * a * c
            if disc >= 0 {
                let sq = sqrt(disc)
                let r1 = (-b - sq) / (2 * a), r2 = (-b + sq) / (2 * a)
                let lo = min(r1, r2), hi = max(r1, r2)
                if a < 0 {
                    intervals = [(max(sLo, lo), min(sHi, hi))]
                } else {
                    intervals = [(sLo, min(sHi, lo)), (max(sLo, hi), sHi)]
                }
            } else if a > 0 {
                intervals = [(sLo, sHi)]
            }
        }

        var loops: [[Pt2]] = []
        for (lo, hi) in intervals where hi - lo > 1e-9 {
            // Chebyshev 节点：端点加密，t=sqrt(g) 在端点竖直切线处不粗糙
            let mid = (lo + hi) / 2, half = (hi - lo) / 2
            var upper: [Pt2] = []
            upper.reserveCapacity(segments + 1)
            for i in 0...segments {
                let s = mid - half * cos(Double(i) / Double(segments) * Double.pi)
                upper.append(Pt2(x: s, y: sqrt(max(g(s), 0))))
            }
            // 上边界左->右 + 下边界右->左（逆时针）
            var loop = upper
            for p in upper.reversed() { loop.append(Pt2(x: p.x, y: -p.y)) }
            loops.append(loop)
        }
        return loops
    }

    // MARK: 等值线追踪（圆环）

    /// marching squares 追踪 f=0 等值线：边上线性插值定位交点，
    /// 线段按端点拼接成闭合轮廓，Chaikin 平滑一轮 + 简化。
    private static func contourLoops(bound: Double, grid: Int,
                                     f: (Double, Double) -> Double) -> [[Pt2]] {
        let step = bound * 2 / Double(grid)
        // 节点值缓存 (grid+1)²
        var values = [Double](repeating: 0, count: (grid + 1) * (grid + 1))
        for j in 0...grid {
            let t = -bound + Double(j) * step
            for i in 0...grid {
                values[j * (grid + 1) + i] = f(-bound + Double(i) * step, t)
            }
        }
        func val(_ i: Int, _ j: Int) -> Double { values[j * (grid + 1) + i] }

        // 每条网格边上的交点（水平边/垂直边各一份，保证相邻格共享同一点）
        // key 编码：水平边 (i,j) i<grid；垂直边加偏移
        var edgePoint: [Int: Pt2] = [:]
        func hPoint(_ i: Int, _ j: Int) -> Pt2? { // (i,j)-(i+1,j)
            let key = j * grid + i
            if let p = edgePoint[key] { return p }
            let v0 = val(i, j), v1 = val(i + 1, j)
            guard (v0 < 0) != (v1 < 0) else { return nil }
            let t = v0 / (v0 - v1)
            let p = Pt2(x: -bound + (Double(i) + t) * step, y: -bound + Double(j) * step)
            edgePoint[key] = p
            return p
        }
        let vOffset = grid * (grid + 1)
        func vPoint(_ i: Int, _ j: Int) -> Pt2? { // (i,j)-(i,j+1)
            let key = vOffset + j * (grid + 1) + i
            if let p = edgePoint[key] { return p }
            let v0 = val(i, j), v1 = val(i, j + 1)
            guard (v0 < 0) != (v1 < 0) else { return nil }
            let t = v0 / (v0 - v1)
            let p = Pt2(x: -bound + Double(i) * step, y: -bound + (Double(j) + t) * step)
            edgePoint[key] = p
            return p
        }

        // 逐格生成等值线段（端点用边 key 标识，便于拼接）
        var adjacency: [Int: [Int]] = [:]
        var pointOf: [Int: Pt2] = [:]
        func addSegment(_ k1: Int, _ p1: Pt2, _ k2: Int, _ p2: Pt2) {
            adjacency[k1, default: []].append(k2)
            adjacency[k2, default: []].append(k1)
            pointOf[k1] = p1
            pointOf[k2] = p2
        }
        for j in 0..<grid {
            for i in 0..<grid {
                // 四边交点按绕格顺序：下、右、上、左
                var crossings: [(Int, Pt2)] = []
                if let p = hPoint(i, j) { crossings.append((j * grid + i, p)) }
                if let p = vPoint(i + 1, j) { crossings.append((vOffset + j * (grid + 1) + i + 1, p)) }
                if let p = hPoint(i, j + 1) { crossings.append(((j + 1) * grid + i, p)) }
                if let p = vPoint(i, j) { crossings.append((vOffset + j * (grid + 1) + i, p)) }
                if crossings.count == 2 {
                    addSegment(crossings[0].0, crossings[0].1, crossings[1].0, crossings[1].1)
                } else if crossings.count == 4 {
                    // 鞍点：按格中心符号决定配对，避免自交
                    let centerInside = f(-bound + (Double(i) + 0.5) * step,
                                         -bound + (Double(j) + 0.5) * step) < 0
                    let cornerInside = val(i, j) < 0
                    if centerInside == cornerInside {
                        addSegment(crossings[0].0, crossings[0].1, crossings[1].0, crossings[1].1)
                        addSegment(crossings[2].0, crossings[2].1, crossings[3].0, crossings[3].1)
                    } else {
                        addSegment(crossings[3].0, crossings[3].1, crossings[0].0, crossings[0].1)
                        addSegment(crossings[1].0, crossings[1].1, crossings[2].0, crossings[2].1)
                    }
                }
            }
        }

        // 沿邻接关系走出闭合轮廓
        var usedPairs = Set<[Int]>()
        var loops: [[Pt2]] = []
        for start in adjacency.keys {
            for next in adjacency[start] ?? [] {
                let pair = [min(start, next), max(start, next)]
                guard !usedPairs.contains(pair) else { continue }
                var loopKeys = [start, next]
                usedPairs.insert(pair)
                var prev = start, cur = next
                while cur != start {
                    let neighbors = adjacency[cur] ?? []
                    guard let nxt = neighbors.first(where: { $0 != prev })
                        ?? neighbors.first else { break }
                    usedPairs.insert([min(cur, nxt), max(cur, nxt)])
                    prev = cur
                    cur = nxt
                    if cur != start { loopKeys.append(cur) }
                    if loopKeys.count > adjacency.count + 4 { break }
                }
                if cur == start, loopKeys.count >= 3 {
                    let pts = loopKeys.compactMap { pointOf[$0] }
                    if pts.count >= 3 { loops.append(pts) }
                }
            }
        }
        // Chaikin 平滑一轮（去 marching squares 的折角）+ 简化控点数
        return loops.map { simplify(chaikin($0), epsilon: 0.008) }
    }

    private static func chaikin(_ loop: [Pt2]) -> [Pt2] {
        guard loop.count >= 3 else { return loop }
        var out: [Pt2] = []
        out.reserveCapacity(loop.count * 2)
        for i in 0..<loop.count {
            let a = loop[i], b = loop[(i + 1) % loop.count]
            out.append(a * 0.75 + b * 0.25)
            out.append(a * 0.25 + b * 0.75)
        }
        return out
    }

    /// Douglas-Peucker 简化闭合轮廓
    private static func simplify(_ loop: [Pt2], epsilon: Double) -> [Pt2] {
        guard loop.count > 8 else { return loop }
        // 以最远点对为锚拆成两条开链分别简化
        var anchor = 0
        var best = -1.0
        for i in 1..<loop.count {
            let d = (loop[i] - loop[0]).length
            if d > best { best = d; anchor = i }
        }
        func chain(_ pts: [Pt2]) -> [Pt2] {
            guard pts.count > 2 else { return pts }
            let a = pts.first!, b = pts.last!
            let ab = b - a
            let len = max(ab.length, 1e-12)
            var maxDist = 0.0, maxIdx = 0
            for i in 1..<(pts.count - 1) {
                let dist = abs(ab.cross(pts[i] - a)) / len
                if dist > maxDist { maxDist = dist; maxIdx = i }
            }
            if maxDist <= epsilon { return [a, b] }
            let left = chain(Array(pts[0...maxIdx]))
            let right = chain(Array(pts[maxIdx...]))
            return left + Array(right.dropFirst())
        }
        let first = chain(Array(loop[0...anchor]))
        let second = chain(Array(loop[anchor...]) + [loop[0]])
        return Array(first.dropLast()) + Array(second.dropLast())
    }

    // MARK: 通用三角化（凸扇形 / 环带条带 / 耳切）

    private static func signedArea(_ loop: [Pt2]) -> Double {
        var sum = 0.0
        for i in 0..<loop.count {
            sum += loop[i].cross(loop[(i + 1) % loop.count])
        }
        return sum / 2
    }

    private static func dedupe(_ loop: [Pt2]) -> [Pt2] {
        var out: [Pt2] = []
        for p in loop {
            if let last = out.last, (p - last).length < 1e-9 { continue }
            out.append(p)
        }
        if out.count > 1, let first = out.first, let last = out.last,
           (first - last).length < 1e-9 {
            out.removeLast()
        }
        return out
    }

    private static func centroid(_ loop: [Pt2]) -> Pt2 {
        var sum = Pt2(x: 0, y: 0)
        for p in loop { sum = sum + p }
        return sum * (1.0 / Double(max(loop.count, 1)))
    }

    private static func isConvex(_ loop: [Pt2]) -> Bool {
        guard loop.count >= 3 else { return false }
        var sign = 0.0
        for i in 0..<loop.count {
            let a = loop[i], b = loop[(i + 1) % loop.count], c = loop[(i + 2) % loop.count]
            let cross = (b - a).cross(c - b)
            if abs(cross) < 1e-12 { continue }
            if sign == 0 { sign = cross }
            else if (cross > 0) != (sign > 0) { return false }
        }
        return true
    }

    private static func pointInPolygon(_ p: Pt2, _ loop: [Pt2]) -> Bool {
        var inside = false
        var j = loop.count - 1
        for i in 0..<loop.count {
            let a = loop[i], b = loop[j]
            if (a.y > p.y) != (b.y > p.y) {
                let xInt = a.x + (p.y - a.y) / (b.y - a.y) * (b.x - a.x)
                if p.x < xInt { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    /// 按包含深度分类外轮廓/孔，逐组三角化
    private static func triangulate(loops: [[Pt2]], segments: Int) -> [[Pt2]] {
        // 深度 = 被多少个其他轮廓包含；偶数外轮廓，奇数孔
        let depths = loops.indices.map { i in
            loops.indices.filter { j in
                j != i && pointInPolygon(loops[i][0], loops[j])
            }.count
        }
        var triangles: [[Pt2]] = []
        for i in loops.indices where depths[i] % 2 == 0 {
            var outer = loops[i]
            if signedArea(outer) < 0 { outer.reverse() } // 统一逆时针
            // 属于此外轮廓的孔：深度 = 外深度+1 且被其包含、面积最小者为父
            var holes: [[Pt2]] = []
            for j in loops.indices where depths[j] == depths[i] + 1
                && pointInPolygon(loops[j][0], loops[i]) {
                // 确认父级是面积最小的包含外轮廓
                let parents = loops.indices.filter {
                    depths[$0] % 2 == 0 && pointInPolygon(loops[j][0], loops[$0])
                }
                if parents.min(by: { abs(signedArea(loops[$0])) < abs(signedArea(loops[$1])) }) == i {
                    var hole = loops[j]
                    if signedArea(hole) > 0 { hole.reverse() } // 孔顺时针
                    holes.append(hole)
                }
            }
            triangles += triangulateGroup(outer: outer, holes: holes, segments: segments)
        }
        return triangles
    }

    private static func triangulateGroup(outer: [Pt2], holes: [[Pt2]],
                                         segments: Int) -> [[Pt2]] {
        if holes.isEmpty {
            if isConvex(outer) {
                // 质心扇形（圆/椭圆/矩形/梯形都走这里，边界光滑）
                let c = centroid(outer)
                return (0..<outer.count).map {
                    [c, outer[$0], outer[($0 + 1) % outer.count]]
                }
            }
            return earClip(outer)
        }
        if holes.count == 1, isConvex(outer), isConvex(holes[0]) {
            // 环带（管道环形面等）：绕孔质心按极角重采样内外轮廓做条带
            let center = centroid(holes[0])
            let outerRing = resampleByAngle(outer, center: center, count: segments)
            let holeRing = resampleByAngle(holes[0], center: center, count: segments)
            if outerRing.count == segments, holeRing.count == segments {
                var tris: [[Pt2]] = []
                for i in 0..<segments {
                    let j = (i + 1) % segments
                    tris.append([outerRing[i], holeRing[i], holeRing[j]])
                    tris.append([outerRing[i], holeRing[j], outerRing[j]])
                }
                return tris
            }
        }
        // 通用：孔桥接进外轮廓后耳切
        var merged = outer
        for hole in holes {
            merged = bridgeHole(outer: merged, hole: hole)
        }
        return earClip(merged)
    }

    /// 凸轮廓绕内点按极角等分重采样（射线求交）
    private static func resampleByAngle(_ loop: [Pt2], center: Pt2, count: Int) -> [Pt2] {
        var out: [Pt2] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            let a = Double(i) / Double(count) * 2 * Double.pi
            let dir = Pt2(x: cos(a), y: sin(a))
            var bestT = Double.greatestFiniteMagnitude
            var best: Pt2?
            for k in 0..<loop.count {
                let p = loop[k], q = loop[(k + 1) % loop.count]
                let edge = q - p
                let denom = dir.cross(edge)
                if abs(denom) < 1e-14 { continue }
                // center + t·dir = p + u·edge
                let t = (p - center).cross(edge) / denom
                let u = (p - center).cross(dir) / denom
                if t > 1e-12, u >= -1e-9, u <= 1 + 1e-9, t < bestT {
                    bestT = t
                    best = center + dir * t
                }
            }
            guard let point = best else { return [] }
            out.append(point)
        }
        return out
    }

    /// 把孔桥接到外轮廓：孔最右点连到最近的可见外顶点
    private static func bridgeHole(outer: [Pt2], hole: [Pt2]) -> [Pt2] {
        guard let holeIdx = hole.indices.max(by: { hole[$0].x < hole[$1].x }) else {
            return outer
        }
        let m = hole[holeIdx]
        let candidates = outer.indices.sorted {
            (outer[$0] - m).length < (outer[$1] - m).length
        }
        var bridgeIdx = candidates.first ?? 0
        for idx in candidates {
            let target = outer[idx]
            // 桥段不与外轮廓边相交（端点除外）、中点在外轮廓内
            var ok = pointInPolygon((m + target) * 0.5, outer)
            if ok {
                for k in 0..<outer.count {
                    let a = outer[k], b = outer[(k + 1) % outer.count]
                    if k == idx || (k + 1) % outer.count == idx { continue }
                    if segmentsIntersect(m, target, a, b) { ok = false; break }
                }
            }
            if ok { bridgeIdx = idx; break }
        }
        let rotatedHole = Array(hole[holeIdx...]) + Array(hole[..<holeIdx])
        return Array(outer[0...bridgeIdx]) + rotatedHole + [m, outer[bridgeIdx]]
            + Array(outer[(bridgeIdx + 1)...])
    }

    private static func segmentsIntersect(_ p1: Pt2, _ p2: Pt2,
                                          _ p3: Pt2, _ p4: Pt2) -> Bool {
        func orient(_ a: Pt2, _ b: Pt2, _ c: Pt2) -> Double { (b - a).cross(c - a) }
        let d1 = orient(p3, p4, p1), d2 = orient(p3, p4, p2)
        let d3 = orient(p1, p2, p3), d4 = orient(p1, p2, p4)
        return ((d1 > 0) != (d2 > 0)) && ((d3 > 0) != (d4 > 0))
            && abs(d1) > 1e-12 && abs(d2) > 1e-12 && abs(d3) > 1e-12 && abs(d4) > 1e-12
    }

    /// 耳切三角化（逆时针简单多边形，含桥接后的带孔多边形）
    private static func earClip(_ polygon: [Pt2]) -> [[Pt2]] {
        var pts = polygon
        if signedArea(pts) < 0 { pts.reverse() }
        var indices = Array(pts.indices)
        var triangles: [[Pt2]] = []
        var guardCount = 0
        while indices.count > 3 {
            guardCount += 1
            if guardCount > pts.count * pts.count * 4 { break } // 防死循环兜底
            var clipped = false
            for pos in 0..<indices.count {
                let prev = indices[(pos + indices.count - 1) % indices.count]
                let cur = indices[pos]
                let next = indices[(pos + 1) % indices.count]
                let a = pts[prev], b = pts[cur], c = pts[next]
                if (b - a).cross(c - b) <= 1e-14 { continue } // 凹角/共线跳过
                // 三角形内不能有其他顶点（桥接重复点除外）
                var empty = true
                for idx in indices where idx != prev && idx != cur && idx != next {
                    let p = pts[idx]
                    if (p - a).length < 1e-12 || (p - b).length < 1e-12
                        || (p - c).length < 1e-12 { continue }
                    if pointInTriangle(p, a, b, c) { empty = false; break }
                }
                if empty {
                    triangles.append([a, b, c])
                    indices.remove(at: pos)
                    clipped = true
                    break
                }
            }
            if !clipped { break }
        }
        if indices.count == 3 {
            triangles.append([pts[indices[0]], pts[indices[1]], pts[indices[2]]])
        }
        return triangles
    }

    private static func pointInTriangle(_ p: Pt2, _ a: Pt2, _ b: Pt2, _ c: Pt2) -> Bool {
        let d1 = (b - a).cross(p - a)
        let d2 = (c - b).cross(p - b)
        let d3 = (a - c).cross(p - c)
        return d1 > 1e-14 && d2 > 1e-14 && d3 > 1e-14
    }
}
