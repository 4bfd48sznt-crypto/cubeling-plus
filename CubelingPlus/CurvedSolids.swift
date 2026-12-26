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
// 截面填充在截面平面内做细网格采样 + 行合并：逐格用解析点-实体包含
// 测试判定（球/圆柱/圆台/圆环/管道各有真实不等式），内部格合并成
// 四边形条带填充，边界边单独描边。由此球截面为圆、圆柱为圆/椭圆/
// 矩形、管道为带内孔的环形、圆环可为双分离区域，均由真实交集形状
// 采样逼近（格距约 0.05），不是变透明冒充。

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

    /// 截面填充四边形与边界线段（世界坐标）。
    /// 在截面平面内建正交基 (u,v)，以约 0.05 格距采样包含测试，
    /// 内部格按行合并为四边形；与外部相邻的格边作为描边线段。
    /// coarse=true 时格距放大约 2.6 倍（滑杆拖动中粗采样保流畅，松手精细重算）
    static func sectionFill(spec: CurvedSpec, center: Vec3, rotation: Mat3, plane: Plane,
                            coarse: Bool = false)
        -> (quads: [[Vec3]], boundary: [(Vec3, Vec3)])
    {
        let nLocal = rotation.applyTranspose(plane.normal)
        let dLocal = plane.d - plane.normal.dot(center) // nLocal·q = dLocal
        let maxProj = supportMax(spec: spec, n: nLocal)
        let minProj = -supportMax(spec: spec, n: -nLocal)
        guard dLocal >= minProj - 1e-9, dLocal <= maxProj + 1e-9 else { return ([], []) }

        // 平面内正交基（局部坐标）
        let ref = abs(nLocal.y) < 0.9 ? Vec3.unitY : Vec3.unitX
        let u = nLocal.cross(ref).normalized
        let v = nLocal.cross(u).normalized
        let origin = nLocal * dLocal // 平面上离中心最近点（局部）

        let bound = spec.boundingRadius
        let cell = max(0.045, bound / 70) * (coarse ? 2.6 : 1.0)
        let steps = Int(ceil(bound * 2 / cell))
        guard steps > 0, steps <= 220 else { return ([], []) }

        // 占用网格：grid[row][col]，row 沿 v，col 沿 u，坐标从 -bound 起
        var grid: [[Bool]] = []
        grid.reserveCapacity(steps)
        for row in 0..<steps {
            let vc = -bound + (Double(row) + 0.5) * cell
            var line: [Bool] = []
            line.reserveCapacity(steps)
            for col in 0..<steps {
                let uc = -bound + (Double(col) + 0.5) * cell
                let p = origin + u * uc + v * vc
                line.append(contains(spec: spec, local: p))
            }
            grid.append(line)
        }

        func worldPoint(uCoord: Double, vCoord: Double) -> Vec3 {
            center + rotation.apply(origin + u * uCoord + v * vCoord)
        }

        var quads: [[Vec3]] = []
        var boundary: [(Vec3, Vec3)] = []
        for row in 0..<steps {
            let v0 = -bound + Double(row) * cell
            let v1 = v0 + cell
            var col = 0
            while col < steps {
                if !grid[row][col] { col += 1; continue }
                // 行内连续内部格合并为一个四边形条带
                var end = col
                while end + 1 < steps && grid[row][end + 1] { end += 1 }
                let u0 = -bound + Double(col) * cell
                let u1 = -bound + Double(end + 1) * cell
                quads.append([
                    worldPoint(uCoord: u0, vCoord: v0),
                    worldPoint(uCoord: u1, vCoord: v0),
                    worldPoint(uCoord: u1, vCoord: v1),
                    worldPoint(uCoord: u0, vCoord: v1)
                ])
                // 边界边：条带上下边逐格判断邻行，左右端边恒为边界
                boundary.append((worldPoint(uCoord: u0, vCoord: v0),
                                 worldPoint(uCoord: u0, vCoord: v1)))
                boundary.append((worldPoint(uCoord: u1, vCoord: v0),
                                 worldPoint(uCoord: u1, vCoord: v1)))
                for c in col...end {
                    let cu0 = -bound + Double(c) * cell
                    let cu1 = cu0 + cell
                    if row == 0 || !grid[row - 1][c] {
                        boundary.append((worldPoint(uCoord: cu0, vCoord: v0),
                                         worldPoint(uCoord: cu1, vCoord: v0)))
                    }
                    if row == steps - 1 || !grid[row + 1][c] {
                        boundary.append((worldPoint(uCoord: cu0, vCoord: v1),
                                         worldPoint(uCoord: cu1, vCoord: v1)))
                    }
                }
                col = end + 1
            }
        }
        return (quads, boundary)
    }
}
