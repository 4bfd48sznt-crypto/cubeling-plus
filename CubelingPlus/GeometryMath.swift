import Foundation
import SceneKit

// MARK: - 基础三维数学（Double 精度，避免 simd API 差异）

struct Vec3: Codable, Hashable, Equatable {
    var x: Double
    var y: Double
    var z: Double

    init(_ x: Double, _ y: Double, _ z: Double) {
        self.x = x; self.y = y; self.z = z
    }
    static let zero = Vec3(0, 0, 0)
    static let unitX = Vec3(1, 0, 0)
    static let unitY = Vec3(0, 1, 0)
    static let unitZ = Vec3(0, 0, 1)

    static func + (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x + b.x, a.y + b.y, a.z + b.z) }
    static func - (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x - b.x, a.y - b.y, a.z - b.z) }
    static func * (a: Vec3, s: Double) -> Vec3 { Vec3(a.x * s, a.y * s, a.z * s) }
    static func / (a: Vec3, s: Double) -> Vec3 { Vec3(a.x / s, a.y / s, a.z / s) }
    static prefix func - (a: Vec3) -> Vec3 { Vec3(-a.x, -a.y, -a.z) }

    func dot(_ b: Vec3) -> Double { x * b.x + y * b.y + z * b.z }
    func cross(_ b: Vec3) -> Vec3 {
        Vec3(y * b.z - z * b.y, z * b.x - x * b.z, x * b.y - y * b.x)
    }
    var length: Double { sqrt(dot(self)) }
    var normalized: Vec3 {
        let l = length
        return l > 1e-12 ? self / l : .zero
    }
    /// 绕单位轴旋转（Rodrigues 公式），angle 为弧度
    func rotated(around axis: Vec3, angle: Double) -> Vec3 {
        let k = axis.normalized
        let c = cos(angle), s = sin(angle)
        return self * c + k.cross(self) * s + k * (k.dot(self) * (1 - c))
    }
    var scn: SCNVector3 { SCNVector3(Float(x), Float(y), Float(z)) }
    /// 线性插值（拼合动画位移用）
    func lerped(to other: Vec3, t: Double) -> Vec3 {
        self + (other - self) * t
    }
}

/// 3x3 旋转矩阵，按列存储：c0/c1/c2 是局部 X/Y/Z 轴在世界坐标中的方向
struct Mat3: Equatable {
    var c0: Vec3
    var c1: Vec3
    var c2: Vec3
    static let identity = Mat3(c0: .unitX, c1: .unitY, c2: .unitZ)

    /// 世界 = R * 局部
    func apply(_ v: Vec3) -> Vec3 { c0 * v.x + c1 * v.y + c2 * v.z }
    /// 局部 = R^T * 世界
    func applyTranspose(_ v: Vec3) -> Vec3 { Vec3(c0.dot(v), c1.dot(v), c2.dot(v)) }

    init(c0: Vec3, c1: Vec3, c2: Vec3) {
        self.c0 = c0; self.c1 = c1; self.c2 = c2
    }

    /// 由欧拉角（度）构造，约定 q = qY * qX * qZ（先绕 Z、再 X、后 Y），
    /// SceneKit 节点用同一四元数，保证渲染姿态与截面数学一致。
    init(eulerDegrees e: Vec3) {
        let q = Quat(axis: .unitY, degrees: e.y)
            .multiplied(by: Quat(axis: .unitX, degrees: e.x))
            .multiplied(by: Quat(axis: .unitZ, degrees: e.z))
        self = q.matrix
    }
}

struct Quat {
    var w: Double
    var x: Double
    var y: Double
    var z: Double

    init(w: Double, x: Double, y: Double, z: Double) {
        self.w = w; self.x = x; self.y = y; self.z = z
    }
    init(axis: Vec3, degrees: Double) {
        let half = degrees * Double.pi / 360.0
        let s = sin(half)
        let a = axis.normalized
        self.init(w: cos(half), x: a.x * s, y: a.y * s, z: a.z * s)
    }
    func multiplied(by o: Quat) -> Quat {
        Quat(w: w * o.w - x * o.x - y * o.y - z * o.z,
             x: w * o.x + x * o.w + y * o.z - z * o.y,
             y: w * o.y - x * o.z + y * o.w + z * o.x,
             z: w * o.z + x * o.y - y * o.x + z * o.w)
    }
    var matrix: Mat3 {
        Mat3(
            c0: Vec3(1 - 2 * (y * y + z * z), 2 * (x * y + z * w), 2 * (x * z - y * w)),
            c1: Vec3(2 * (x * y - z * w), 1 - 2 * (x * x + z * z), 2 * (y * z + x * w)),
            c2: Vec3(2 * (x * z + y * w), 2 * (y * z - x * w), 1 - 2 * (x * x + y * y))
        )
    }
    var scn: SCNQuaternion { SCNQuaternion(Float(x), Float(y), Float(z), Float(w)) }

    static func eulerDegrees(_ e: Vec3) -> Quat {
        Quat(axis: .unitY, degrees: e.y)
            .multiplied(by: Quat(axis: .unitX, degrees: e.x))
            .multiplied(by: Quat(axis: .unitZ, degrees: e.z))
    }

    var normalized: Quat {
        let length = sqrt(w * w + x * x + y * y + z * z)
        guard length > 1e-12 else { return Quat(w: 1, x: 0, y: 0, z: 0) }
        return Quat(w: w / length, x: x / length, y: y / length, z: z / length)
    }

    /// 球面线性插值（拼合动画姿态过渡，连贯无跳变）
    func slerped(to other: Quat, t: Double) -> Quat {
        let a = normalized
        var b = other.normalized
        var dot = a.w * b.w + a.x * b.x + a.y * b.y + a.z * b.z
        if dot < 0 {
            b = Quat(w: -b.w, x: -b.x, y: -b.y, z: -b.z)
            dot = -dot
        }
        let clampedT = min(1, max(0, t))
        if dot > 0.9995 {
            return Quat(w: a.w + (b.w - a.w) * clampedT,
                        x: a.x + (b.x - a.x) * clampedT,
                        y: a.y + (b.y - a.y) * clampedT,
                        z: a.z + (b.z - a.z) * clampedT).normalized
        }
        let theta = acos(min(1, max(-1, dot)))
        let sinTheta = sin(theta)
        let wa = sin((1 - clampedT) * theta) / sinTheta
        let wb = sin(clampedT * theta) / sinTheta
        return Quat(w: a.w * wa + b.w * wb,
                    x: a.x * wa + b.x * wb,
                    y: a.y * wa + b.y * wb,
                    z: a.z * wa + b.z * wb).normalized
    }
}

// MARK: - 平面与截面求交

/// 平面：normal · p = d，normal 为单位向量。
/// 约定 normal 指向的一侧（有符号距离 > 0）为「前方」（框架透明化），
/// 背侧为「后方」（保持实体），与少爷要求一致；翻转保留侧即 normal 取反。
struct Plane {
    var normal: Vec3
    var d: Double

    init(normal: Vec3, point: Vec3) {
        let n = normal.normalized
        self.normal = n
        self.d = n.dot(point)
    }
    func signedDistance(to p: Vec3) -> Double { normal.dot(p) - d }
    var flipped: Plane {
        var p = Plane(normal: -normal, point: normal * d)
        p.d = -d
        return p
    }
    /// 平面上的一个点
    var point: Vec3 { normal * d }
}

enum SectionClass {
    case behind   // 截面后方：实体保留
    case front    // 截面前方（挡住截面）：只留框架、面透明
    case cut      // 被平面切到：框架 + 截面多边形填充
}

enum SectionMath {
    /// 单位立方体 12 条棱的端点（局部坐标，中心为原点，半边长 0.5）
    static let cubeEdges: [(Vec3, Vec3)] = {
        var corners: [Vec3] = []
        for sx in [-0.5, 0.5] {
            for sy in [-0.5, 0.5] {
                for sz in [-0.5, 0.5] {
                    corners.append(Vec3(sx, sy, sz))
                }
            }
        }
        var edges: [(Vec3, Vec3)] = []
        for i in 0..<corners.count {
            for j in (i + 1)..<corners.count {
                let a = corners[i], b = corners[j]
                let diff = [abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z)]
                if diff.filter({ $0 > 0.9 }).count == 1 {
                    edges.append((a, b))
                }
            }
        }
        return edges
    }()

    /// 对一个方块做截面分类。
    /// - center: 方块中心世界坐标
    /// - rotation: 方块所属对象的旋转矩阵（局部轴 -> 世界）
    /// 原理：把平面变换到方块局部坐标，法向 n' = R^T n，
    /// 方块在法向上的半宽 = (|n'x|+|n'y|+|n'z|)/2，
    /// 中心有符号距离超出半宽即整块在某一侧，否则被切。
    static func classify(center: Vec3, rotation: Mat3, plane: Plane) -> SectionClass {
        let dist = plane.signedDistance(to: center)
        let nLocal = rotation.applyTranspose(plane.normal)
        let halfExtent = (abs(nLocal.x) + abs(nLocal.y) + abs(nLocal.z)) / 2
        if dist > halfExtent + 1e-9 { return .front }
        if dist < -halfExtent - 1e-9 { return .behind }
        return .cut
    }

    /// 计算平面与一个方块的截面多边形（世界坐标顶点，已按环绕顺序排序）。
    /// 逐棱求交点 -> 去重 -> 在平面内建二维基排序 -> 返回有序顶点（3~6 个）。
    /// 平面只擦过顶点/棱（交点少于 3 个或面积近零）时返回空数组。
    static func intersectionPolygon(center: Vec3, rotation: Mat3, plane: Plane) -> [Vec3] {
        // 平面变换到方块局部坐标：n'·q = d'，q 为相对方块中心的局部坐标
        let nLocal = rotation.applyTranspose(plane.normal)
        let dLocal = plane.d - plane.normal.dot(center)

        var points: [Vec3] = []
        for (a, b) in cubeEdges {
            let da = nLocal.dot(a) - dLocal
            let db = nLocal.dot(b) - dLocal
            if abs(da) < 1e-9 && abs(db) < 1e-9 {
                // 棱落在平面内，两端点都是截面顶点
                points.append(a)
                points.append(b)
            } else if abs(da) < 1e-9 {
                points.append(a)
            } else if abs(db) < 1e-9 {
                points.append(b)
            } else if (da < 0) != (db < 0) {
                let t = da / (da - db)
                points.append(a + (b - a) * t)
            }
        }
        // 去重
        var unique: [Vec3] = []
        for p in points {
            if !unique.contains(where: { ($0 - p).length < 1e-7 }) {
                unique.append(p)
            }
        }
        guard unique.count >= 3 else { return [] }

        // 在截面平面内建立正交基 (u, v)，按极角排序
        let centroid = unique.reduce(Vec3.zero) { $0 + $1 } / Double(unique.count)
        let ref = abs(nLocal.y) < 0.9 ? Vec3.unitY : Vec3.unitX
        let u = nLocal.cross(ref).normalized
        let v = nLocal.cross(u).normalized
        let sorted = unique.sorted { p1, p2 in
            let a1 = atan2((p1 - centroid).dot(v), (p1 - centroid).dot(u))
            let a2 = atan2((p2 - centroid).dot(v), (p2 - centroid).dot(u))
            return a1 < a2
        }
        // 面积检查：退化（共线）则不画
        var area2 = 0.0
        for i in 0..<sorted.count {
            let p = sorted[i] - centroid
            let q = sorted[(i + 1) % sorted.count] - centroid
            area2 += p.cross(q).dot(nLocal)
        }
        guard abs(area2) > 1e-7 else { return [] }

        return sorted.map { center + rotation.apply($0) }
    }
}
