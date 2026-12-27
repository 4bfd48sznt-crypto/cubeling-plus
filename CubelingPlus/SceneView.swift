import SwiftUI
import SceneKit
import UIKit
import QuartzCore

/// 触觉反馈（v6）。
/// iPad 本身无震动马达：用 Apple Pencil Pro 笔身触觉
/// （iPadOS 18+ UICanvasFeedbackGenerator，吸附=alignment、
/// 形状变化/完成=pathComplete，#available 守卫，低版本静默）；
/// iPhone 用 UIImpactFeedbackGenerator。吸附与形状变化分开触发，
/// 拖动中节流防连震。
enum Haptics {
    /// 画布视图弱引用（UICanvasFeedbackGenerator 需要绑定视图）
    private static weak var canvasView: UIView?
    private static var lastAlignmentAt: TimeInterval = 0
    private static var lastShapeAt: TimeInterval = 0

    static func registerCanvas(_ view: UIView) { canvasView = view }

    static func tap() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    /// 吸附到位（15°/层面对齐/刻度跨越）：Pencil alignment + iPhone 轻 impact
    static func alignment(at point: CGPoint? = nil) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastAlignmentAt > 0.07 else { return }
        lastAlignmentAt = now
        if #available(iOS 18.0, *), let view = canvasView {
            UICanvasFeedbackGenerator(view: view)
                .alignmentOccurred(at: point ?? CGPoint(x: view.bounds.midX,
                                                         y: view.bounds.midY))
        }
        if UIDevice.current.userInterfaceIdiom == .phone {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
    }

    /// 截面形状变化/完成：Pencil pathComplete + iPhone 较重 impact
    static func shapeChanged(at point: CGPoint? = nil) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastShapeAt > 0.09 else { return }
        lastShapeAt = now
        if #available(iOS 18.0, *), let view = canvasView {
            UICanvasFeedbackGenerator(view: view)
                .pathCompleted(at: point ?? CGPoint(x: view.bounds.midX,
                                                     y: view.bounds.midY))
        }
        if UIDevice.current.userInterfaceIdiom == .phone {
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        }
    }
}

/// SCNView 子类：手柄/箭头触摸优先于相机控制。
/// touchesBegan 命中手柄（48pt 内）即锁定相机并接管拖动，
/// 未命中走 super（SceneKit 原生旋转/缩放）。手指与 Pencil 同路。
final class CubeSCNView: SCNView {
    weak var coordinator: CubeSceneView.Coordinator?
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let touch = touches.first,
           coordinator?.beginHandleTouch(at: touch.location(in: self)) == true {
            return
        }
        super.touchesBegan(touches, with: event)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if coordinator?.isDraggingHandle == true, let touch = touches.first {
            coordinator?.moveHandleTouch(to: touch.location(in: self))
            return
        }
        super.touchesMoved(touches, with: event)
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if coordinator?.isDraggingHandle == true, let touch = touches.first {
            coordinator?.endHandleTouch(at: touch.location(in: self), cancelled: false)
            return
        }
        super.touchesEnded(touches, with: event)
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if coordinator?.isDraggingHandle == true, let touch = touches.first {
            coordinator?.endHandleTouch(at: touch.location(in: self), cancelled: true)
            return
        }
        super.touchesCancelled(touches, with: event)
    }
}

/// 3D 视图：SceneKit 渲染多对象 + 自由截面 + 模式化点按编辑。
///
/// 建模精致化：方块边长 0.99（间距 1.0，缝隙仅 0.01）、小倒角 0.02；
/// 每面贴共享纹理（同色底 + 深色细描边 + 顶部微高光），贴合的同时
/// 边缘线条克制清晰；4x 多重采样抗锯齿。
///
/// 流畅与动画：
/// - 几何/材质全部按颜色共享复用（正常/选中/幽灵三套），不逐块创建；
/// - 节点增量同步：只增删变化的方块节点，相机常驻原生控制；
/// - 离散变换（90°旋转/翻转/平移/撤销）用 SCNTransaction 补间，
///   方块增删用缩放 pop 动画；滑杆类连续变化不加动画、直接跟手；
/// - 截面滑杆步进量化（UI 层），每 tick 只做分类 + 小多边形重建。
struct CubeSceneView: UIViewRepresentable {
    @ObservedObject var store: StructureStore
    var isometricRequest: Int
    /// 截面正对视角请求计数（变化时相机平滑转到正对截面）
    var sectionCameraRequest: Int = 0

    func makeCoordinator() -> Coordinator { Coordinator(store: store) }

    func makeUIView(context: Context) -> SCNView {
        let view = CubeSCNView()
        view.coordinator = context.coordinator
        Haptics.registerCanvas(view)
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = false
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling2X // iPad 视网膜下 2x 足够清晰，比 4x 省一半填充开销，拖动更跟手
        // 目标 120 帧：ProMotion 设备（iPad Pro/iPhone Pro）满帧 120，
        // 60Hz 设备（如 iPad Air M2）由系统自动钳制到 60 满帧，不虚假宣传
        view.preferredFramesPerSecond = 120
        view.rendersContinuously = false
        view.isJitteringEnabled = false

        let scene = SCNScene()
        view.scene = scene

        let cameraNode = SCNNode()
        cameraNode.camera = SCNCamera()
        cameraNode.camera?.zNear = 0.1
        cameraNode.camera?.zFar = 300
        cameraNode.camera?.fieldOfView = 42
        let d = Float(store.gridSize) * 1.25
        cameraNode.position = SCNVector3(d, d * 0.85, d)
        cameraNode.look(at: SCNVector3(0, 1.2, 0))
        scene.rootNode.addChildNode(cameraNode)
        view.pointOfView = cameraNode
        context.coordinator.cameraNode = cameraNode

        // 主光 + 补光 + 环境光：面与面之间明暗分明，有体积感
        let key = SCNNode()
        key.light = SCNLight()
        key.light?.type = .directional
        key.light?.intensity = 950
        key.light?.castsShadow = false
        key.position = SCNVector3(9, 15, 7)
        key.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(key)

        let fill = SCNNode()
        fill.light = SCNLight()
        fill.light?.type = .directional
        fill.light?.intensity = 320
        fill.position = SCNVector3(-10, 6, -8)
        fill.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(fill)

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 430
        scene.rootNode.addChildNode(ambient)

        let world = SCNNode()
        world.name = "world"
        scene.rootNode.addChildNode(world)
        context.coordinator.worldNode = world
        context.coordinator.sceneView = view

        let tap = UITapGestureRecognizer(target: context.coordinator,
                                         action: #selector(Coordinator.handleTap(_:)))
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)

        // Pencil 悬停（iPad Pro/Air M2 + Pencil Pro）：唤醒手柄 + 落点预览
        let hover = UIHoverGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleHover(_:)))
        view.addGestureRecognizer(hover)

        // v9.1：首帧先让界面上屏，场景同步放到下一轮 runloop，
        // 避免大存档同步堵住启动帧被系统看门狗杀掉（黑屏闪退）
        DispatchQueue.main.async { [weak coordinator = context.coordinator] in
            coordinator?.sync(force: true)
        }
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.store = store
        // 相机/动画请求先于 revision 同步处理（播放/暂停/scrub 不 bump revision）
        context.coordinator.handleExternalRequests(sectionCameraRequest: sectionCameraRequest)
        context.coordinator.sync(force: false)
        if context.coordinator.lastIsometricRequest != isometricRequest {
            context.coordinator.lastIsometricRequest = isometricRequest
            context.coordinator.moveCameraToIsometric()
        }
    }

    // MARK: - 共享几何/材质

    enum SharedAssets {
        static let normalGeometries: [SCNBox] = (0..<Palette.count).map { makeBox(color: $0, style: .normal) }
        static let selectedGeometries: [SCNBox] = (0..<Palette.count).map { makeBox(color: $0, style: .selected) }
        static let ghostGeometries: [SCNBox] = (0..<Palette.count).map { makeBox(color: $0, style: .ghost) }
        static let edgeGeometries: [SCNGeometry] = (0..<Palette.count).map {
            makeEdges(color: Palette.uiColor($0).darker(by: 0.35))
        }
        static let sectionEdgeGeometry: SCNGeometry = makeEdges(color: Palette.pickMarker)

        enum Style { case normal, selected, ghost, cut }

        private static func makeBox(color: Int, style: Style) -> SCNBox {
            // 边长 0.99 + 倒角 0.02：几乎无缝贴合，棱边仍能接住高光
            let box = SCNBox(width: 0.99, height: 0.99, length: 0.99, chamferRadius: 0.02)
            let mat = SCNMaterial()
            mat.diffuse.contents = faceTexture(color: Palette.uiColor(color))
            mat.lightingModel = .blinn
            mat.specular.contents = UIColor.white.withAlphaComponent(0.35)
            mat.shininess = 0.4
            switch style {
            case .normal, .cut:
                break
            case .selected:
                mat.emission.contents = Palette.uiColor(color).withAlphaComponent(0.28)
            case .ghost:
                // 挡截面的方块：面几乎全透明，只靠框架线条示意
                mat.transparency = 0.07
                mat.isDoubleSided = true
                mat.writesToDepthBuffer = false
                mat.lightingModel = .constant
            }
            box.materials = [mat]
            return box
        }

        /// 方块面纹理：同色底 + 深色细描边 + 顶部微高光（共享，每色一份）
        private static func faceTexture(color: UIColor) -> UIImage {
            let size = CGSize(width: 128, height: 128)
            return UIGraphicsImageRenderer(size: size).image { ctx in
                let rect = CGRect(origin: .zero, size: size)
                color.setFill()
                ctx.fill(rect)
                // 顶部微高光渐变
                let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                          colors: [UIColor.white.withAlphaComponent(0.16).cgColor,
                                                   UIColor.clear.cgColor] as CFArray,
                                          locations: [0, 0.55])
                if let gradient {
                    ctx.cgContext.drawLinearGradient(gradient,
                                                     start: CGPoint(x: 0, y: 0),
                                                     end: CGPoint(x: 0, y: size.height),
                                                     options: [])
                }
                // 细描边
                color.darker(by: 0.32).withAlphaComponent(0.85).setStroke()
                ctx.cgContext.setLineWidth(5)
                ctx.cgContext.stroke(rect.insetBy(dx: 2.5, dy: 2.5))
            }
        }

        /// 12 条棱的线框几何（无对角线，比 SCNBox 线框干净）
        private static func makeEdges(color: UIColor) -> SCNGeometry {
            let h: Float = 0.498
            var vertices: [SCNVector3] = []
            var indices: [Int32] = []
            for (a, b) in SectionMath.cubeEdges {
                let base = Int32(vertices.count)
                vertices.append(SCNVector3(Float(a.x) * 2 * h, Float(a.y) * 2 * h, Float(a.z) * 2 * h))
                vertices.append(SCNVector3(Float(b.x) * 2 * h, Float(b.y) * 2 * h, Float(b.z) * 2 * h))
                indices.append(base)
                indices.append(base + 1)
            }
            let source = SCNGeometrySource(vertices: vertices)
            let element = SCNGeometryElement(indices: indices, primitiveType: .line)
            let geometry = SCNGeometry(sources: [source], elements: [element])
            let mat = SCNMaterial()
            mat.diffuse.contents = color
            mat.lightingModel = .constant
            geometry.materials = [mat]
            return geometry
        }

        // MARK: 曲面体几何/材质（按参数+颜色+样式缓存，截面滑杆拖动时
        // 分类翻转不再反复重建高分段几何/材质）

        private static var curvedGeometryCache: [String: SCNGeometry] = [:]
        private static var curvedOutlineCache: [String: SCNGeometry] = [:]
        private static var curvedMaterialCache: [String: SCNMaterial] = [:]
        static func curvedMaterial(color: Int, style: Style) -> SCNMaterial {
            let cacheKey = "\(color)|\(style)"
            if let cached = curvedMaterialCache[cacheKey] { return cached }
            let material = makeCurvedMaterial(color: color, style: style)
            curvedMaterialCache[cacheKey] = material
            return material
        }

        private static func makeCurvedMaterial(color: Int, style: Style) -> SCNMaterial {
            let mat = SCNMaterial()
            mat.diffuse.contents = Palette.uiColor(color)
            mat.lightingModel = .blinn
            mat.specular.contents = UIColor.white.withAlphaComponent(0.45)
            mat.shininess = 0.55
            switch style {
            case .normal:
                break
            case .selected:
                mat.emission.contents = Palette.uiColor(color).withAlphaComponent(0.28)
            case .ghost:
                mat.transparency = 0.10
                mat.isDoubleSided = true
                mat.writesToDepthBuffer = false
                mat.lightingModel = .constant
            case .cut:
                // v8：被切曲面体保持自身实体色，几何在 CPU 端按截面
                // 平面真实裁剪（clippedCurvedGeometry），不再用 shader——
                // v7 shader 运行时编译失败时 SceneKit 回退品红色整球，
                // 少爷真机实测截面颜色不区分。双面渲染避免切口内壁
                // 因背面剔除透视，橙红填充盖住切口。
                mat.isDoubleSided = true
            }
            return mat
        }

        /// 曲面体几何（带材质缓存版）：相同参数/颜色/样式直接复用，
        /// 避免滑杆拖动时反复创建 72 分段几何
        static func curvedGeometry(spec: CurvedSpec, color: Int, style: Style) -> SCNGeometry {
            let cacheKey = "\(spec.kind.rawValue)|\(spec.radius)|\(spec.secondaryRadius)|\(spec.height)|\(color)|\(style)"
            if let cached = curvedGeometryCache[cacheKey] { return cached }
            if curvedGeometryCache.count > 96 { curvedGeometryCache.removeAll() }
            let geometry = makeCurvedGeometry(spec: spec)
            geometry.materials = [curvedMaterial(color: color, style: style)]
            curvedGeometryCache[cacheKey] = geometry
            return geometry
        }


        // MARK: 被切曲面体 CPU 几何裁剪（v8，替代 shader）
        //
        // v7 用 shaderModifiers discard 裁前方，真机 shader 编译失败
        // 整球回退品红色、截面橙红被盖住。v8 改为参数化网格逐三角
        // Sutherland–Hodgman 裁剪：纯 CPU 数学、无运行时编译风险，
        // 后方保持自身实体色，橙红填充盖切口。网格数千三角，
        // 拖动中 coarse 降段数；单条缓存避免同平面重复裁剪。

        private struct MeshVertex {
            var p: Vec3
            var n: Vec3
            func lerped(to other: MeshVertex, t: Double) -> MeshVertex {
                MeshVertex(p: p + (other.p - p) * t,
                           n: (n + (other.n - n) * t).normalized)
            }
        }

        private static var lastClippedKey = ""
        private static var lastClippedGeometry: SCNGeometry?

        /// 按截面平面裁剪后的曲面体几何（局部坐标，保留 n·q<=d 一侧）
        static func clippedCurvedGeometry(spec: CurvedSpec, color: Int,
                                          normalLocal: Vec3, dLocal: Double,
                                          coarse: Bool) -> SCNGeometry {
            func q(_ v: Double) -> Int { v.isFinite ? Int(min(1e9, max(-1e9, (v * 10000).rounded()))) : 0 }
            let key = "\(spec.kind.rawValue)|\(spec.radius)|\(spec.secondaryRadius)|\(spec.height)|\(color)|\(coarse)|\(q(normalLocal.x)),\(q(normalLocal.y)),\(q(normalLocal.z)),\(q(dLocal))"
            if key == lastClippedKey, let cached = lastClippedGeometry {
                return cached
            }
            var vertices: [SCNVector3] = []
            var normals: [SCNVector3] = []
            var indices: [Int32] = []
            for tri in parametricTriangles(spec: spec, coarse: coarse) {
                // Sutherland–Hodgman：逐边保留有符号距离 <=0 的部分
                var poly = tri
                var clipped: [MeshVertex] = []
                for i in 0..<poly.count {
                    let cur = poly[i]
                    let prev = poly[(i + poly.count - 1) % poly.count]
                    let dCur = normalLocal.dot(cur.p) - dLocal
                    let dPrev = normalLocal.dot(prev.p) - dLocal
                    if dCur <= 1e-9 {
                        if dPrev > 1e-9 {
                            clipped.append(prev.lerped(to: cur, t: dPrev / (dPrev - dCur)))
                        }
                        clipped.append(cur)
                    } else if dPrev <= 1e-9 {
                        clipped.append(prev.lerped(to: cur, t: dPrev / (dPrev - dCur)))
                    }
                }
                poly = clipped
                guard poly.count >= 3 else { continue }
                let base = Int32(vertices.count)
                for v in poly {
                    vertices.append(v.p.scn)
                    normals.append(v.n.scn)
                }
                for i in 1..<(poly.count - 1) {
                    indices.append(base)
                    indices.append(base + Int32(i))
                    indices.append(base + Int32(i + 1))
                }
            }
            let geometry = SCNGeometry(
                sources: [SCNGeometrySource(vertices: vertices),
                          SCNGeometrySource(normals: normals)],
                elements: [SCNGeometryElement(indices: indices,
                                              primitiveType: .triangles)])
            geometry.materials = [curvedMaterial(color: color, style: .cut)]
            lastClippedKey = key
            lastClippedGeometry = geometry
            return geometry
        }

        /// 曲面体参数化三角网格（局部坐标、解析法线），供 CPU 裁剪。
        /// 与 makeCurvedGeometry 的原生几何同尺寸同朝向（轴为 Y）。
        private static func parametricTriangles(spec: CurvedSpec,
                                                coarse: Bool) -> [[MeshVertex]] {
            var tris: [[MeshVertex]] = []
            func quad(_ a: MeshVertex, _ b: MeshVertex,
                      _ c: MeshVertex, _ d: MeshVertex) {
                tris.append([a, b, c])
                tris.append([a, c, d])
            }
            let radial = coarse ? 40 : 64
            // 回转侧面：半径随 y 线性（圆柱/圆台/管道内外壁共用）
            func side(radiusBottom rb: Double, radiusTop rt: Double,
                      flip: Bool = false) {
                let h = spec.height
                let slope = (rt - rb) / h
                func vertex(_ theta: Double, top: Bool) -> MeshVertex {
                    let r = top ? rt : rb
                    let y = top ? h / 2 : -h / 2
                    var n = Vec3(cos(theta), -slope, sin(theta)).normalized
                    if flip { n = -n }
                    return MeshVertex(p: Vec3(cos(theta) * r, y, sin(theta) * r), n: n)
                }
                for i in 0..<radial {
                    let t0 = Double(i) / Double(radial) * 2 * Double.pi
                    let t1 = Double(i + 1) / Double(radial) * 2 * Double.pi
                    if flip {
                        quad(vertex(t0, top: false), vertex(t0, top: true),
                             vertex(t1, top: true), vertex(t1, top: false))
                    } else {
                        quad(vertex(t0, top: false), vertex(t1, top: false),
                             vertex(t1, top: true), vertex(t0, top: true))
                    }
                }
            }
            func disc(radius: Double, y: Double, up: Bool) {
                let n = Vec3(0, up ? 1 : -1, 0)
                let center = MeshVertex(p: Vec3(0, y, 0), n: n)
                for i in 0..<radial {
                    let t0 = Double(i) / Double(radial) * 2 * Double.pi
                    let t1 = Double(i + 1) / Double(radial) * 2 * Double.pi
                    let a = MeshVertex(p: Vec3(cos(t0) * radius, y, sin(t0) * radius), n: n)
                    let b = MeshVertex(p: Vec3(cos(t1) * radius, y, sin(t1) * radius), n: n)
                    tris.append(up ? [center, b, a] : [center, a, b])
                }
            }
            func annulus(inner: Double, outer: Double, y: Double, up: Bool) {
                let n = Vec3(0, up ? 1 : -1, 0)
                func vertex(_ theta: Double, _ r: Double) -> MeshVertex {
                    MeshVertex(p: Vec3(cos(theta) * r, y, sin(theta) * r), n: n)
                }
                for i in 0..<radial {
                    let t0 = Double(i) / Double(radial) * 2 * Double.pi
                    let t1 = Double(i + 1) / Double(radial) * 2 * Double.pi
                    if up {
                        quad(vertex(t0, inner), vertex(t0, outer),
                             vertex(t1, outer), vertex(t1, inner))
                    } else {
                        quad(vertex(t0, inner), vertex(t1, inner),
                             vertex(t1, outer), vertex(t0, outer))
                    }
                }
            }
            switch spec.kind {
            case .sphere:
                let latSteps = coarse ? 24 : 40
                let lonSteps = coarse ? 36 : 60
                func vertex(lat: Double, lon: Double) -> MeshVertex {
                    let r = cos(lat) * spec.radius
                    let p = Vec3(cos(lon) * r, sin(lat) * spec.radius, sin(lon) * r)
                    return MeshVertex(p: p, n: p.normalized)
                }
                for i in 0..<latSteps {
                    let lat0 = -Double.pi / 2 + Double(i) / Double(latSteps) * Double.pi
                    let lat1 = -Double.pi / 2 + Double(i + 1) / Double(latSteps) * Double.pi
                    for j in 0..<lonSteps {
                        let lon0 = Double(j) / Double(lonSteps) * 2 * Double.pi
                        let lon1 = Double(j + 1) / Double(lonSteps) * 2 * Double.pi
                        quad(vertex(lat: lat0, lon: lon0), vertex(lat: lat0, lon: lon1),
                             vertex(lat: lat1, lon: lon1), vertex(lat: lat1, lon: lon0))
                    }
                }
            case .cylinder:
                side(radiusBottom: spec.radius, radiusTop: spec.radius)
                disc(radius: spec.radius, y: spec.height / 2, up: true)
                disc(radius: spec.radius, y: -spec.height / 2, up: false)
            case .frustum:
                side(radiusBottom: spec.radius, radiusTop: spec.secondaryRadius)
                disc(radius: spec.secondaryRadius, y: spec.height / 2, up: true)
                disc(radius: spec.radius, y: -spec.height / 2, up: false)
            case .pipe:
                side(radiusBottom: spec.radius, radiusTop: spec.radius)
                side(radiusBottom: spec.secondaryRadius,
                     radiusTop: spec.secondaryRadius, flip: true)
                annulus(inner: spec.secondaryRadius, outer: spec.radius,
                        y: spec.height / 2, up: true)
                annulus(inner: spec.secondaryRadius, outer: spec.radius,
                        y: -spec.height / 2, up: false)
            case .torus:
                let uSteps = coarse ? 44 : 72
                let vSteps = coarse ? 22 : 36
                func vertex(u: Double, v: Double) -> MeshVertex {
                    let ring = spec.radius + cos(v) * spec.secondaryRadius
                    let p = Vec3(cos(u) * ring, sin(v) * spec.secondaryRadius,
                                 sin(u) * ring)
                    let n = Vec3(cos(v) * cos(u), sin(v), cos(v) * sin(u))
                    return MeshVertex(p: p, n: n)
                }
                for i in 0..<uSteps {
                    let u0 = Double(i) / Double(uSteps) * 2 * Double.pi
                    let u1 = Double(i + 1) / Double(uSteps) * 2 * Double.pi
                    for j in 0..<vSteps {
                        let v0 = Double(j) / Double(vSteps) * 2 * Double.pi
                        let v1 = Double(j + 1) / Double(vSteps) * 2 * Double.pi
                        quad(vertex(u: u0, v: v0), vertex(u: u1, v: v0),
                             vertex(u: u1, v: v1), vertex(u: u0, v: v1))
                    }
                }
            }
            return tris
        }

        /// 曲面体轮廓线（带线色缓存版，未裁剪）
        static func curvedOutlineGeometry(spec: CurvedSpec, lineColor: UIColor) -> SCNGeometry {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            lineColor.getRed(&r, green: &g, blue: &b, alpha: &a)
            let cacheKey = "\(spec.kind.rawValue)|\(spec.radius)|\(spec.secondaryRadius)|\(spec.height)|\(r)|\(g)|\(b)"
            if let cached = curvedOutlineCache[cacheKey] { return cached }
            if curvedOutlineCache.count > 96 { curvedOutlineCache.removeAll() }
            let geometry = outlineGeometry(segments: curvedOutlineSegments(spec: spec),
                                           lineColor: lineColor)
            curvedOutlineCache[cacheKey] = geometry
            return geometry
        }

        /// 被切曲面体轮廓线：线段在 CPU 端按截面平面裁剪，只留后方
        /// （v8 替代 v7 的裁剪 shader，shader 编译失败会整球品红）。
        /// normalLocal/dLocal 为截面平面在对象局部坐标的方程 n·q=d，
        /// 保留 n·q<=d 一侧，与实体裁剪/截面填充同一约定。
        static func clippedOutlineGeometry(spec: CurvedSpec, lineColor: UIColor,
                                           normalLocal: Vec3, dLocal: Double) -> SCNGeometry {
            var kept: [(Vec3, Vec3)] = []
            for (a, b) in curvedOutlineSegments(spec: spec) {
                let da = normalLocal.dot(a) - dLocal
                let db = normalLocal.dot(b) - dLocal
                if da <= 1e-9 && db <= 1e-9 {
                    kept.append((a, b))
                } else if da <= 1e-9 || db <= 1e-9 {
                    let t = da / (da - db)
                    let hit = a + (b - a) * t
                    kept.append(da <= 1e-9 ? (a, hit) : (hit, b))
                }
            }
            return outlineGeometry(segments: kept, lineColor: lineColor)
        }

        private static func outlineGeometry(segments: [(Vec3, Vec3)],
                                            lineColor: UIColor) -> SCNGeometry {
            var vertices: [SCNVector3] = []
            var indices: [Int32] = []
            vertices.reserveCapacity(segments.count * 2)
            indices.reserveCapacity(segments.count * 2)
            for (a, b) in segments {
                let base = Int32(vertices.count)
                vertices.append(a.scn)
                vertices.append(b.scn)
                indices.append(base)
                indices.append(base + 1)
            }
            let geometry = SCNGeometry(
                sources: [SCNGeometrySource(vertices: vertices)],
                elements: [SCNGeometryElement(indices: indices, primitiveType: .line)])
            let lineMat = SCNMaterial()
            lineMat.diffuse.contents = lineColor
            lineMat.lightingModel = .constant
            geometry.materials = [lineMat]
            return geometry
        }

        /// 截面填充/描边/选点连线共享材质（不再每 tick 新建）
        static let sectionFillMaterial: SCNMaterial = {
            let mat = SCNMaterial()
            mat.diffuse.contents = Palette.sectionFill
            // v8：自发光拉满，橙红截面在任何光照/球体颜色下都醒目区分
            mat.emission.contents = Palette.sectionFill
            mat.isDoubleSided = true
            mat.lightingModel = .constant
            mat.writesToDepthBuffer = true
            mat.readsFromDepthBuffer = true
            return mat
        }()
        static let sectionOutlineMaterial: SCNMaterial = {
            let mat = SCNMaterial()
            mat.diffuse.contents = UIColor.white
            mat.lightingModel = .constant
            return mat
        }()
        static let pickLineMaterial: SCNMaterial = {
            let mat = SCNMaterial()
            mat.diffuse.contents = Palette.pickMarker
            mat.lightingModel = .constant
            return mat
        }()

        /// 曲面体几何：原生几何为主，空心管道为 SCNTube 真实空心管
        private static func makeCurvedGeometry(spec: CurvedSpec) -> SCNGeometry {
            switch spec.kind {
            case .cylinder:
                let g = SCNCylinder(radius: CGFloat(spec.radius),
                                    height: CGFloat(spec.height))
                g.radialSegmentCount = 72
                g.heightSegmentCount = 1
                return g
            case .sphere:
                let g = SCNSphere(radius: CGFloat(spec.radius))
                g.segmentCount = 64
                g.isGeodesic = false
                return g
            case .frustum:
                let g = SCNCone(topRadius: CGFloat(spec.secondaryRadius),
                                bottomRadius: CGFloat(spec.radius),
                                height: CGFloat(spec.height))
                g.radialSegmentCount = 72
                g.heightSegmentCount = 1
                return g
            case .torus:
                let g = SCNTorus(ringRadius: CGFloat(spec.radius),
                                 pipeRadius: CGFloat(spec.secondaryRadius))
                g.ringSegmentCount = 80
                g.pipeSegmentCount = 40
                return g
            case .pipe:
                // SCNTube：真实空心管（外壁+内壁+端环面）
                let g = SCNTube(innerRadius: CGFloat(spec.secondaryRadius),
                                outerRadius: CGFloat(spec.radius),
                                height: CGFloat(spec.height))
                g.radialSegmentCount = 72
                g.heightSegmentCount = 1
                return g
            }
        }

        /// 曲面体轮廓线段（前方/被切时框架呈现）：特征圆 + 纵线，无三角对角线
        private static func curvedOutlineSegments(spec: CurvedSpec) -> [(Vec3, Vec3)] {
            var segments: [(Vec3, Vec3)] = []
            func circle(radius: Double, y: Double, count: Int = 64) {
                for i in 0..<count {
                    let a0 = Double(i) / Double(count) * 2 * Double.pi
                    let a1 = Double(i + 1) / Double(count) * 2 * Double.pi
                    segments.append((Vec3(cos(a0) * radius, y, sin(a0) * radius),
                                     Vec3(cos(a1) * radius, y, sin(a1) * radius)))
                }
            }
            func meridian(radiusAt: (Double) -> Double, yRange: (Double, Double), angle: Double) {
                let steps = 24
                for i in 0..<steps {
                    let t0 = Double(i) / Double(steps)
                    let t1 = Double(i + 1) / Double(steps)
                    let y0 = yRange.0 + (yRange.1 - yRange.0) * t0
                    let y1 = yRange.0 + (yRange.1 - yRange.0) * t1
                    let r0 = radiusAt(t0), r1 = radiusAt(t1)
                    segments.append((Vec3(cos(angle) * r0, y0, sin(angle) * r0),
                                     Vec3(cos(angle) * r1, y1, sin(angle) * r1)))
                }
            }
            switch spec.kind {
            case .cylinder:
                circle(radius: spec.radius, y: spec.height / 2)
                circle(radius: spec.radius, y: -spec.height / 2)
                for k in 0..<8 {
                    meridian(radiusAt: { _ in spec.radius },
                             yRange: (-spec.height / 2, spec.height / 2),
                             angle: Double(k) * Double.pi / 4)
                }
            case .sphere:
                circle(radius: spec.radius, y: 0)
                for k in 0..<4 {
                    let a = Double(k) * Double.pi / 4
                    // 经线圆（竖直平面内）
                    let steps = 48
                    for i in 0..<steps {
                        let t0 = Double(i) / Double(steps) * 2 * Double.pi
                        let t1 = Double(i + 1) / Double(steps) * 2 * Double.pi
                        segments.append((
                            Vec3(cos(a) * cos(t0) * spec.radius, sin(t0) * spec.radius,
                                 sin(a) * cos(t0) * spec.radius),
                            Vec3(cos(a) * cos(t1) * spec.radius, sin(t1) * spec.radius,
                                 sin(a) * cos(t1) * spec.radius)))
                    }
                }
            case .frustum:
                circle(radius: spec.radius, y: -spec.height / 2)
                circle(radius: spec.secondaryRadius, y: spec.height / 2)
                for k in 0..<8 {
                    meridian(radiusAt: { t in
                        spec.radius + (spec.secondaryRadius - spec.radius) * t
                    }, yRange: (-spec.height / 2, spec.height / 2),
                       angle: Double(k) * Double.pi / 4)
                }
            case .torus:
                circle(radius: spec.radius + spec.secondaryRadius, y: 0)
                circle(radius: spec.radius - spec.secondaryRadius, y: 0)
                circle(radius: spec.radius, y: spec.secondaryRadius)
                circle(radius: spec.radius, y: -spec.secondaryRadius)
                for k in 0..<8 {
                    let a = Double(k) * Double.pi / 4
                    let steps = 32
                    for i in 0..<steps {
                        let t0 = Double(i) / Double(steps) * 2 * Double.pi
                        let t1 = Double(i + 1) / Double(steps) * 2 * Double.pi
                        segments.append((
                            Vec3(cos(a) * (spec.radius + cos(t0) * spec.secondaryRadius),
                                 sin(t0) * spec.secondaryRadius,
                                 sin(a) * (spec.radius + cos(t0) * spec.secondaryRadius)),
                            Vec3(cos(a) * (spec.radius + cos(t1) * spec.secondaryRadius),
                                 sin(t1) * spec.secondaryRadius,
                                 sin(a) * (spec.radius + cos(t1) * spec.secondaryRadius))))
                    }
                }
            case .pipe:
                circle(radius: spec.radius, y: spec.height / 2)
                circle(radius: spec.radius, y: -spec.height / 2)
                circle(radius: spec.secondaryRadius, y: spec.height / 2)
                circle(radius: spec.secondaryRadius, y: -spec.height / 2)
                for k in 0..<8 {
                    let a = Double(k) * Double.pi / 4
                    meridian(radiusAt: { _ in spec.radius },
                             yRange: (-spec.height / 2, spec.height / 2), angle: a)
                    meridian(radiusAt: { _ in spec.secondaryRadius },
                             yRange: (-spec.height / 2, spec.height / 2), angle: a)
                }
            }
            return segments
        }

        static let markerGeometry: SCNSphere = {
            let sphere = SCNSphere(radius: 0.1)
            let mat = SCNMaterial()
            mat.diffuse.contents = Palette.pickMarker
            mat.emission.contents = Palette.pickMarker.withAlphaComponent(0.7)
            mat.lightingModel = .constant
            sphere.materials = [mat]
            return sphere
        }()
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var store: StructureStore
        weak var sceneView: SCNView?
        weak var worldNode: SCNNode?
        weak var cameraNode: SCNNode?
        var lastIsometricRequest: Int = 0

        private var objectNodes: [UUID: SCNNode] = [:]
        private var curvedNodes: [UUID: SCNNode] = [:]
        private var curvedStyles: [UUID: String] = [:]
        private var cubeNodes: [String: SCNNode] = [:]       // "objID:blockID"
        private var dyingNodes: [String: SCNNode] = [:]
        private var nodeStyles: [String: String] = [:]
        private var lastClassification: [String: SectionClass] = [:]
        private var floorNode: SCNNode?
        private var lastGridSize: Int = -1
        private var sectionFillNode: SCNNode?
        private var sectionOutlineNode: SCNNode?
        private var sectionPlaneNode: SCNNode?
        private var markerNodes: [SCNNode] = []
        private var pickLineNode: SCNNode?
        private var lastRevision: Int = -1
        private var lastPickCount: Int = 0
        // 相机请求/拼合动画播放状态
        private var lastSectionCameraRequest: Int = 0
        private var lastCameraCaptureRequest: Int = 0
        private var lastCameraRestoreRequest: Int = 0
        private var lastAssemblySession: Int = 0
        /// 逐个拼合已落位计数（落位震动/脉冲只触发一次，scrub 回退重置）
        private var assemblyLandedSeen: Int = 0
        private var lastAssemblyProgressSeen: Double = 0
        private var displayLink: CADisplayLink?
        private var lastFrameTimestamp: CFTimeInterval = 0
        private var internalProgress: Double = 0
        private var lastWrittenProgress: Double = -1
        // 性能：滑杆拖动同步节流 + 截面被切清单缓存（避免重复分类/查子节点）
        private var lastSyncUptime: TimeInterval = 0
        private var pendingSyncWork: DispatchWorkItem?
        private var cutCubes: [(center: Vec3, rotation: Mat3)] = []
        private var cutCurved: [(spec: CurvedSpec, center: Vec3, rotation: Mat3)] = []
        private var edgeNodes: [String: SCNNode] = [:]
        /// 方块节点键缓存，避免每次同步为每块拼 UUID 字符串
        private var cubeKeyCache: [UUID: String] = [:]
        // v6 手柄/箭头 gizmo 状态
        var handleNodes: [SCNNode] = []
        var arrowNode: SCNNode?
        var previewNode: SCNNode?
        var handlesAwake = false
        var collapseWork: DispatchWorkItem?
        var lastHandleWakeRequest = 0
        var dragKind: DragKind?
        var dragStartPoint = CGPoint.zero
        var dragLastPoint = CGPoint.zero
        var dragStartRotation = 0.0
        var dragStartOffset = 0.0
        var dragSnapped = false
        var suppressNextTap = false
        var lastShapeSignature = ""
        enum DragKind { case rotateHandle(Int), arrow }
        var isDraggingHandle: Bool { dragKind != nil }

        init(store: StructureStore) { self.store = store }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        func moveCameraToIsometric() {
            guard let cameraNode else { return }
            let d = Float(store.gridSize) * 1.25
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0.6
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            cameraNode.position = SCNVector3(d, d * 0.85, d)
            cameraNode.look(at: SCNVector3(0, 1.2, 0))
            SCNTransaction.commit()
            sceneView?.setNeedsDisplay()
        }

        /// 处理相机与拼合动画的外部请求（每次 SwiftUI 更新都检查）
        func handleExternalRequests(sectionCameraRequest: Int) {
            if lastHandleWakeRequest != store.handleWakeRequest {
                lastHandleWakeRequest = store.handleWakeRequest
                wakeHandles()
            }
            if lastSectionCameraRequest != sectionCameraRequest {
                lastSectionCameraRequest = sectionCameraRequest
                moveCameraToSectionFaceOn()
            }
            if lastCameraCaptureRequest != store.cameraCaptureRequest {
                lastCameraCaptureRequest = store.cameraCaptureRequest
                captureCameraForCard()
            }
            if lastCameraRestoreRequest != store.cameraRestoreRequest {
                lastCameraRestoreRequest = store.cameraRestoreRequest
                if let pose = store.cameraRestorePose {
                    restoreCamera(pose)
                }
            }
            // 拼合动画会话/播放/scrub
            if store.assemblyActive {
                if lastAssemblySession != store.assemblySession {
                    lastAssemblySession = store.assemblySession
                    assemblyLandedSeen = 0
                    lastAssemblyProgressSeen = 0
                    internalProgress = store.assemblyProgress
                    lastWrittenProgress = store.assemblyProgress
                    applyAssemblyProgress(internalProgress)
                } else if abs(store.assemblyProgress - lastWrittenProgress) > 0.0005 {
                    // 用户拖动进度条 scrub（与播放回写区分）
                    internalProgress = store.assemblyProgress
                    lastWrittenProgress = store.assemblyProgress
                    applyAssemblyProgress(internalProgress)
                }
                if store.assemblyPlaying {
                    startDisplayLinkIfNeeded()
                } else {
                    stopDisplayLink()
                }
            } else {
                stopDisplayLink()
            }
        }

        /// 一键正对截面：相机平滑转到截面法向方向，看真实截面形状不畸变。
        /// 从截面前方（框架透明一侧）看过去，橙红截面填充正对镜头。
        func moveCameraToSectionFaceOn() {
            guard let cameraNode, let plane = store.currentPlane else {
                store.toast = "先生成截面，再点正对截面"
                return
            }
            // 目标点：场景中心在截面平面上的投影
            let sceneCenter = Vec3(0, 2, 0)
            let target = sceneCenter - plane.normal * plane.signedDistance(to: sceneCenter)
            let distance = Double(store.gridSize) * 1.55
            let position = target + plane.normal * distance
            // 上方向：世界 Y 在截面平面内的投影（截面接近水平时退化用 Z）
            var up = Vec3.unitY - plane.normal * plane.normal.dot(.unitY)
            if up.length < 0.2 {
                up = Vec3.unitZ - plane.normal * plane.normal.dot(.unitZ)
            }
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0.7
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            cameraNode.position = position.scn
            cameraNode.look(at: target.scn, up: up.normalized.scn, localFront: SCNVector3(0, 0, -1))
            SCNTransaction.commit()
            sceneView?.setNeedsDisplay()
            Haptics.tap()
        }

        /// 保存题卡时回填当前相机位姿
        private func captureCameraForCard() {
            guard let cameraNode else {
                store.completeSaveCard(camera: nil)
                return
            }
            let p = cameraNode.presentation.position
            let o = cameraNode.presentation.orientation
            let pose = CameraPose(position: Vec3(Double(p.x), Double(p.y), Double(p.z)),
                                  qw: Double(o.w), qx: Double(o.x),
                                  qy: Double(o.y), qz: Double(o.z))
            // 异步回调，避免在视图更新周期内改 Published 状态
            DispatchQueue.main.async { [weak self] in
                self?.store.completeSaveCard(camera: pose)
            }
        }

        /// 打开题卡时平滑恢复相机视角
        private func restoreCamera(_ pose: CameraPose) {
            guard let cameraNode else { return }
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0.7
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            cameraNode.position = pose.position.scn
            cameraNode.orientation = SCNQuaternion(Float(pose.qx), Float(pose.qy),
                                                   Float(pose.qz), Float(pose.qw))
            SCNTransaction.commit()
            sceneView?.setNeedsDisplay()
        }

        // MARK: 拼合动画播放（CADisplayLink 最高 120fps 直接驱动节点，不重建场景）

        private func startDisplayLinkIfNeeded() {
            guard displayLink == nil else { return }
            lastFrameTimestamp = 0
            let link = CADisplayLink(target: self, selector: #selector(assemblyFrame(_:)))
            // ProMotion 设备 120 帧驱动拼合动画，60Hz 设备自动钳制
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        private func stopDisplayLink() {
            displayLink?.invalidate()
            displayLink = nil
        }

        @objc private func assemblyFrame(_ link: CADisplayLink) {
            guard store.assemblyActive, store.assemblyPlaying else {
                stopDisplayLink()
                return
            }
            if lastFrameTimestamp == 0 {
                lastFrameTimestamp = link.timestamp
                return
            }
            let dt = min(link.timestamp - lastFrameTimestamp, 0.05)
            lastFrameTimestamp = link.timestamp
            internalProgress += dt * store.assemblySpeed / store.assemblyDuration
            if internalProgress >= 1 {
                internalProgress = 1
                applyAssemblyProgress(1)
                lastWrittenProgress = 1
                store.assemblyProgress = 1
                store.assemblyPlaying = false
                stopDisplayLink()
                Haptics.success()
                return
            }
            applyAssemblyProgress(internalProgress)
            // 进度条回写节流（约每 1% 一次），避免 SwiftUI 60fps 重绘面板
            if abs(internalProgress - lastWrittenProgress) > 0.01 {
                lastWrittenProgress = internalProgress
                store.assemblyProgress = internalProgress
            }
        }

        /// 按进度插值所有对象节点位姿（方块与曲面体同路，逐个顺序）
        func applyAssemblyProgress(_ progress: Double) {
            // 落位反馈：播放中每件落位轻震 + 轻微缩放脉冲；
            // scrub 回退时重置计数，重新播放到该件再触发
            let landed = store.assemblyLandedCount(progress: progress)
            if progress < lastAssemblyProgressSeen - 0.001 {
                assemblyLandedSeen = landed
            } else if store.assemblyPlaying, landed > assemblyLandedSeen {
                Haptics.alignment()
                if landed - 1 < store.assemblyOrder.count,
                   let node = objectNodes[store.assemblyOrder[landed - 1]] {
                    node.removeAction(forKey: "assembly-land")
                    let pulse = SCNAction.sequence([
                        SCNAction.scale(to: 1.045, duration: 0.09),
                        SCNAction.scale(to: 1.0, duration: 0.16)
                    ])
                    pulse.timingMode = .easeOut
                    node.runAction(pulse, forKey: "assembly-land")
                }
                assemblyLandedSeen = landed
            }
            lastAssemblyProgressSeen = progress
            for object in store.objects {
                guard let node = objectNodes[object.id],
                      let pose = store.assemblyPose(objectID: object.id, progress: progress)
                else { continue }
                node.position = (store.worldFromLocal(object.centroid) + pose.offset).scn
                node.orientation = Quat.eulerDegrees(pose.euler).scn
            }
            sceneView?.setNeedsDisplay()
        }

        // MARK: 手势（模式分离，防误触）

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            if suppressNextTap { suppressNextTap = false; return }
            // 拼合演示期间防误触：点按不编辑（相机旋转/缩放仍可用）
            guard !store.assemblyActive, let view = sceneView else { return }
            let hits = view.hitTest(gesture.location(in: view),
                                    options: [.searchMode: SCNHitTestSearchMode.all.rawValue])
            struct CubeHit {
                var objectID: UUID
                var blockID: UUID
                var key: String
                var worldNormal: Vec3
                var worldPoint: Vec3
            }
            var cubeHits: [CubeHit] = []
            var curvedHits: [(objectID: UUID, key: String, worldPoint: Vec3, worldNormal: Vec3)] = []
            var floorPoint: Vec3?
            for hit in hits {
                guard let name = hit.node.name else { continue }
                if name.hasPrefix("cube:") {
                    let parts = name.split(separator: ":")
                    if parts.count == 3,
                       let oid = UUID(uuidString: String(parts[1])),
                       let bid = UUID(uuidString: String(parts[2])) {
                        cubeHits.append(CubeHit(
                            objectID: oid, blockID: bid, key: "\(parts[1]):\(parts[2])",
                            worldNormal: Vec3(Double(hit.worldNormal.x),
                                              Double(hit.worldNormal.y),
                                              Double(hit.worldNormal.z)),
                            worldPoint: Vec3(Double(hit.worldCoordinates.x),
                                             Double(hit.worldCoordinates.y),
                                             Double(hit.worldCoordinates.z))))
                    }
                } else if name.hasPrefix("curved:") {
                    let parts = name.split(separator: ":")
                    if parts.count == 2, let oid = UUID(uuidString: String(parts[1])) {
                        curvedHits.append((oid, "curved:\(parts[1])",
                                           Vec3(Double(hit.worldCoordinates.x),
                                                Double(hit.worldCoordinates.y),
                                                Double(hit.worldCoordinates.z)),
                                           Vec3(Double(hit.worldNormal.x),
                                                Double(hit.worldNormal.y),
                                                Double(hit.worldNormal.z))))
                    }
                } else if name == "floor", floorPoint == nil {
                    floorPoint = Vec3(Double(hit.worldCoordinates.x),
                                      Double(hit.worldCoordinates.y),
                                      Double(hit.worldCoordinates.z))
                }
            }
            // 编辑类操作优先命中实体块（穿过幽灵框架点到后面的实体）
            let solidHit = cubeHits.first { lastClassification[$0.key] != .front && lastClassification[$0.key] != .cut }
            let editHit = solidHit ?? cubeHits.first
            let solidCurvedHit = curvedHits.first {
                lastClassification[$0.key] != .front && lastClassification[$0.key] != .cut
            }
            let curvedHit = solidCurvedHit ?? curvedHits.first

            switch store.mode {
            case .view:
                // 只选中对象，绝不改模型
                if let hit = editHit {
                    store.selectObject(id: hit.objectID)
                    Haptics.tap()
                } else if let hit = curvedHit {
                    store.selectObject(id: hit.objectID)
                    Haptics.tap()
                }
            case .add:
                if let selected = store.selectedObject, selected.isEmpty {
                    // 空对象第一块：用户点选的位置即第一块（底板/已有物体表面），
                    // 不再自动生成在固定位置
                    if let hit = editHit, let object = store.object(id: hit.objectID),
                       let block = object.blocks.first(where: { $0.id == hit.blockID }) {
                        // 相邻格世界中心 = 被点方块中心 + 法向主导轴单位向量
                        let n = hit.worldNormal
                        let ax = abs(n.x), ay = abs(n.y), az = abs(n.z)
                        let step: Vec3
                        if ax >= ay && ax >= az { step = Vec3(n.x >= 0 ? 1 : -1, 0, 0) }
                        else if ay >= az { step = Vec3(0, n.y >= 0 ? 1 : -1, 0) }
                        else { step = Vec3(0, 0, n.z >= 0 ? 1 : -1) }
                        let center = store.worldCenter(object: object, block: block) + step
                        store.placeFirstBlockInSelectedEmptyObject(worldCenter: center)
                        Haptics.tap()
                    } else if let hit = curvedHit {
                        // 点曲面体表面：沿法向外推后吸附到最近格中心
                        let raw = hit.worldPoint + hit.worldNormal.normalized * 0.6
                        let center = Vec3(floor(raw.x) + 0.5,
                                          max(0.5, floor(raw.y) + 0.5),
                                          floor(raw.z) + 0.5)
                        store.placeFirstBlockInSelectedEmptyObject(worldCenter: center)
                        Haptics.tap()
                    } else if let point = floorPoint {
                        // 点底板：第一块精确落在点击格（计入空对象平移/姿态换算）
                        let n = Double(store.gridSize)
                        let cellX = min(max(Int(floor(point.x + n / 2)), 0), store.gridSize - 1)
                        let cellZ = min(max(Int(floor(point.z + n / 2)), 0), store.gridSize - 1)
                        let center = Vec3(Double(cellX) - n / 2 + 0.5, 0.5,
                                          Double(cellZ) - n / 2 + 0.5)
                        store.placeFirstBlockInSelectedEmptyObject(worldCenter: center)
                        Haptics.tap()
                    } else {
                        store.toast = "点底板或已有物体表面，你点的位置就是第一块"
                    }
                } else if editHit == nil, let hit = curvedHit {
                    store.selectObject(id: hit.objectID)
                    store.toast = "曲面体不能加方块，可调尺寸/锁定/变换拼合"
                    Haptics.tap()
                } else if let hit = editHit, let object = store.object(id: hit.objectID),
                   let block = object.blocks.first(where: { $0.id == hit.blockID }) {
                    // 世界法向 -> 对象局部法向，取主导轴，在该面外侧加块
                    let local = object.rotation.applyTranspose(hit.worldNormal)
                    let ax = abs(local.x), ay = abs(local.y), az = abs(local.z)
                    var dx = 0, dy = 0, dz = 0
                    if ax >= ay && ax >= az { dx = local.x >= 0 ? 1 : -1 }
                    else if ay >= az { dy = local.y >= 0 ? 1 : -1 }
                    else { dz = local.z >= 0 ? 1 : -1 }
                    store.addBlock(objectID: hit.objectID,
                                   x: block.x + dx, y: block.y + dy, z: block.z + dz)
                    Haptics.tap()
                } else if let point = floorPoint {
                    let n = Double(store.gridSize)
                    let cellX = min(max(Int(floor(point.x + n / 2)), 0), store.gridSize - 1)
                    let cellZ = min(max(Int(floor(point.z + n / 2)), 0), store.gridSize - 1)
                    store.addBlockOnFloor(cellX: cellX, cellZ: cellZ)
                    Haptics.tap()
                }
            case .erase:
                if let hit = editHit {
                    store.removeBlock(objectID: hit.objectID, blockID: hit.blockID)
                    Haptics.tap()
                } else if let hit = curvedHit {
                    // 防误删：曲面体整对象删除走对象菜单二次确认
                    store.selectObject(id: hit.objectID)
                    store.toast = "曲面体请在对象列表菜单里删除（防误删）"
                    Haptics.tap()
                }
            case .paint:
                if let hit = editHit {
                    store.paintBlock(objectID: hit.objectID, blockID: hit.blockID)
                    Haptics.tap()
                } else if let hit = curvedHit {
                    store.paintWholeObject(id: hit.objectID)
                    Haptics.tap()
                }
            case .sectionPick:
                // 选点取最近的命中表面（幽灵框架的表面点同样有效），
                // 记录所属对象，删除该对象时选点同步清理
                if let hit = cubeHits.first {
                    store.addPickedPoint(hit.worldPoint, ownerID: hit.objectID)
                    Haptics.tap()
                } else if let hit = curvedHit {
                    store.addPickedPoint(hit.worldPoint, ownerID: hit.objectID)
                    Haptics.tap()
                } else if let point = floorPoint {
                    store.addPickedPoint(Vec3(point.x, 0, point.z), ownerID: nil)
                    Haptics.tap()
                }
            }
        }

        // MARK: 同步（增量 + 补间动画）

        func sync(force: Bool) {
            guard worldNode != nil else { return }
            if !force && store.revision == lastRevision { return }
            // 滑杆连续拖动节流：场景同步最多约 60fps（120Hz 滑杆 tick 减半，
            // 相机/动画仍可 120 帧），尾帧由定时补上，避免每 tick 全量重算
            if !force && store.continuousDragActive {
                let now = ProcessInfo.processInfo.systemUptime
                if now - lastSyncUptime < 1.0 / 60.0 {
                    if pendingSyncWork == nil {
                        let work = DispatchWorkItem { [weak self] in
                            self?.pendingSyncWork = nil
                            self?.sync(force: false)
                        }
                        pendingSyncWork = work
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.017, execute: work)
                    }
                    return
                }
            }
            pendingSyncWork?.cancel()
            pendingSyncWork = nil
            lastSyncUptime = ProcessInfo.processInfo.systemUptime
            lastRevision = store.revision
            let duration = store.consumeAnimationDuration()

            if store.gridSize != lastGridSize {
                rebuildFloor()
                lastGridSize = store.gridSize
            }

            SCNTransaction.begin()
            SCNTransaction.animationDuration = duration
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            syncObjectsAndCubes(animateNew: duration > 0)
            SCNTransaction.commit()

            if store.assemblyActive {
                // 演示期间截面/选点标记暂时隐藏（对象在移动，截面无意义），
                // 节点位姿由动画进度驱动，退出后 sync 恢复
                sectionFillNode?.isHidden = true
                sectionOutlineNode?.isHidden = true
                sectionPlaneNode?.isHidden = true
                markerNodes.forEach { $0.isHidden = true }
                pickLineNode?.isHidden = true
                handleNodes.forEach { $0.isHidden = true }
                arrowNode?.isHidden = true
                previewNode?.isHidden = true
                applyAssemblyProgress(internalProgress)
            } else {
                updateSectionVisuals()
                updatePickMarkers()
            }
            sceneView?.setNeedsDisplay()
        }

        private func key(objectID: UUID, blockID: UUID) -> String {
            if let cached = cubeKeyCache[blockID] { return cached }
            if cubeKeyCache.count > 4096 { cubeKeyCache.removeAll() }
            let value = "\(objectID.uuidString):\(blockID.uuidString)"
            cubeKeyCache[blockID] = value
            return value
        }

        private func syncObjectsAndCubes(animateNew: Bool) {
            guard let world = worldNode else { return }
            let plane = store.currentPlane
            var seenObjects = Set<UUID>()
            var seenCubes = Set<String>()
            var seenCurved = Set<UUID>()
            var classification: [String: SectionClass] = [:]
            classification.reserveCapacity(store.totalBlocks + store.objects.count)
            cutCubes.removeAll(keepingCapacity: true)
            cutCurved.removeAll(keepingCapacity: true)

            for object in store.objects {
                seenObjects.insert(object.id)
                let objectNode: SCNNode
                if let existing = objectNodes[object.id] {
                    objectNode = existing
                } else {
                    objectNode = SCNNode()
                    objectNode.name = "object:\(object.id.uuidString)"
                    world.addChildNode(objectNode)
                    objectNodes[object.id] = objectNode
                }
                objectNode.position = store.objectNodePosition(object).scn
                objectNode.orientation = Quat.eulerDegrees(object.euler).scn

                let centroid = object.centroid
                let rotation = object.rotation
                let nodeOrigin = store.objectNodePosition(object)
                let isSelected = object.id == store.selectedObjectID
                for block in object.blocks {
                    let k = key(objectID: object.id, blockID: block.id)
                    seenCubes.insert(k)
                    let color = ((block.colorIndex % Palette.count) + Palette.count) % Palette.count

                    // 截面分类
                    var cls: SectionClass = .behind
                    if let plane {
                        let center = nodeOrigin + rotation.apply(block.localCenter - centroid)
                        cls = SectionMath.classify(center: center, rotation: rotation, plane: plane)
                    }
                    classification[k] = cls
                    if cls == .cut {
                        let center = nodeOrigin + rotation.apply(block.localCenter - centroid)
                        cutCubes.append((center, rotation))
                    }

                    let style: String
                    let geometry: SCNBox
                    switch cls {
                    case .behind:
                        style = isSelected ? "sel\(color)" : "nor\(color)"
                        geometry = isSelected ? SharedAssets.selectedGeometries[color]
                                              : SharedAssets.normalGeometries[color]
                    case .front, .cut:
                        style = "gho\(color)"
                        geometry = SharedAssets.ghostGeometries[color]
                    }

                    let node: SCNNode
                    if let dying = dyingNodes[k] {
                        // 撤销恢复了正在消失的块：取消动画复活
                        dying.removeAllActions()
                        dying.scale = SCNVector3(1, 1, 1)
                        dying.opacity = 1
                        dyingNodes.removeValue(forKey: k)
                        cubeNodes[k] = dying
                        node = dying
                    } else if let existing = cubeNodes[k] {
                        node = existing
                    } else {
                        node = SCNNode()
                        node.name = "cube:\(object.id.uuidString):\(block.id.uuidString)"
                        objectNode.addChildNode(node)
                        cubeNodes[k] = node
                        if animateNew {
                            node.scale = SCNVector3(0.01, 0.01, 0.01)
                            let pop = SCNAction.scale(to: 1.0, duration: 0.28)
                            pop.timingMode = .easeOut
                            node.runAction(pop)
                        }
                    }
                    if node.parent !== objectNode {
                        node.removeFromParentNode()
                        objectNode.addChildNode(node)
                    }
                    node.position = (block.localCenter - centroid).scn
                    if nodeStyles[k] != style {
                        node.geometry = geometry
                        nodeStyles[k] = style
                    }
                    node.renderingOrder = (cls == .behind) ? 0 : 5
                    updateEdgeChild(of: node, key: k, cls: cls, color: color)
                }

                // 曲面体对象（与方块同级，参与截面分类）
                if let spec = object.curved {
                    seenCurved.insert(object.id)
                    let ckey = "curved:\(object.id.uuidString)"
                    var cls: SectionClass = .behind
                    if let plane {
                        cls = CurvedSectionMath.classify(spec: spec, center: nodeOrigin,
                                                         rotation: rotation, plane: plane)
                    }
                    classification[ckey] = cls
                    if cls == .cut {
                        cutCurved.append((spec, nodeOrigin, rotation))
                    }
                    let color = ((object.colorIndex % Palette.count) + Palette.count) % Palette.count
                    let styleName: String
                    let style: SharedAssets.Style
                    switch cls {
                    case .behind:
                        style = isSelected ? .selected : .normal
                        styleName = isSelected ? "sel" : "nor"
                    case .front:
                        style = .ghost
                        styleName = "gho"
                    case .cut:
                        // 实体色 + shader 裁前方（v7），不再整只 ghost
                        style = .cut
                        styleName = "cut"
                    }
                    // v8：被切时指纹含截面平面（局部方程量化），平面一动
                    // 就重裁几何；拖动中 coarse 降段数，松手精细重裁
                    let clipNormalLocal = plane.map { rotation.applyTranspose($0.normal) }
                    let clipDLocal = plane.map { $0.d - $0.normal.dot(nodeOrigin) }
                    let clipKey: String
                    if cls == .cut, let n = clipNormalLocal, let d = clipDLocal {
                        func q(_ v: Double) -> Int { v.isFinite ? Int(min(1e9, max(-1e9, (v * 10000).rounded()))) : 0 }
                        clipKey = "clip\(q(n.x)),\(q(n.y)),\(q(n.z)),\(q(d))|\(store.continuousDragActive)"
                    } else {
                        clipKey = "-"
                    }
                    let fingerprint = "\(spec.kind.rawValue)|\(spec.radius)|\(spec.secondaryRadius)|\(spec.height)|\(color)|\(styleName)|\(clipKey)"
                    let node: SCNNode
                    if let existing = curvedNodes[object.id] {
                        node = existing
                    } else {
                        node = SCNNode()
                        node.name = ckey
                        objectNode.addChildNode(node)
                        curvedNodes[object.id] = node
                        if animateNew {
                            node.scale = SCNVector3(0.01, 0.01, 0.01)
                            let pop = SCNAction.scale(to: 1.0, duration: 0.3)
                            pop.timingMode = .easeOut
                            node.runAction(pop)
                        }
                    }
                    if node.parent !== objectNode {
                        node.removeFromParentNode()
                        objectNode.addChildNode(node)
                    }
                    node.position = SCNVector3(0, 0, 0)
                    if curvedStyles[object.id] != fingerprint {
                        if cls == .cut, let n = clipNormalLocal, let d = clipDLocal {
                            // CPU 裁剪几何：后方自身实体色，前方真实消失，
                            // 橙红填充盖切口（v8，不用 shader）
                            node.geometry = SharedAssets.clippedCurvedGeometry(
                                spec: spec, color: color,
                                normalLocal: n, dLocal: d,
                                coarse: store.continuousDragActive)
                        } else {
                            node.geometry = SharedAssets.curvedGeometry(
                                spec: spec, color: color, style: style)
                        }
                        curvedStyles[object.id] = fingerprint
                        // 前方：特征轮廓线框架；被切：只留后方轮廓线，
                        // 用自身深色（不再用品红，避免与选点标记混淆）
                        node.childNode(withName: "curved-edge", recursively: false)?
                            .removeFromParentNode()
                        if cls != .behind {
                            let lineColor = Palette.uiColor(color).darker(by: 0.3)
                            let outline: SCNGeometry
                            if cls == .cut, let n = clipNormalLocal, let d = clipDLocal {
                                outline = SharedAssets.clippedOutlineGeometry(
                                    spec: spec, lineColor: lineColor,
                                    normalLocal: n, dLocal: d)
                            } else {
                                outline = SharedAssets.curvedOutlineGeometry(
                                    spec: spec, lineColor: lineColor)
                            }
                            let edgeNode = SCNNode(geometry: outline)
                            edgeNode.name = "curved-edge"
                            edgeNode.renderingOrder = 6
                            node.addChildNode(edgeNode)
                        }
                    }
                    node.renderingOrder = (cls == .behind) ? 0 : 5
                }
            }

            // 删除消失的方块（缩小淡出动画）
            for (k, node) in cubeNodes where !seenCubes.contains(k) {
                cubeNodes.removeValue(forKey: k)
                nodeStyles.removeValue(forKey: k)
                edgeNodes.removeValue(forKey: k)
                if animateNew {
                    dyingNodes[k] = node
                    let shrink = SCNAction.group([
                        SCNAction.scale(to: 0.01, duration: 0.2),
                        SCNAction.fadeOut(duration: 0.2)
                    ])
                    shrink.timingMode = .easeIn
                    node.runAction(shrink) { [weak self, weak node] in
                        node?.removeFromParentNode()
                        self?.dyingNodes.removeValue(forKey: k)
                    }
                } else {
                    node.removeFromParentNode()
                }
            }
            // 删除消失的曲面体节点
            for (oid, node) in curvedNodes where !seenCurved.contains(oid) {
                curvedNodes.removeValue(forKey: oid)
                curvedStyles.removeValue(forKey: oid)
                if animateNew {
                    let shrink = SCNAction.group([
                        SCNAction.scale(to: 0.01, duration: 0.2),
                        SCNAction.fadeOut(duration: 0.2)
                    ])
                    shrink.timingMode = .easeIn
                    node.runAction(shrink) { [weak node] in
                        node?.removeFromParentNode()
                    }
                } else {
                    node.removeFromParentNode()
                }
            }
            // 删除消失的对象
            for (oid, node) in objectNodes where !seenObjects.contains(oid) {
                // 其方块已在上面走消失动画时，对象节点等动画完再移除
                let hasDying = dyingNodes.keys.contains { $0.hasPrefix(oid.uuidString) }
                    || node.childNodes.contains { ($0.name ?? "").hasPrefix("curved:") }
                if hasDying {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        node.removeFromParentNode()
                    }
                } else {
                    node.removeFromParentNode()
                }
                objectNodes.removeValue(forKey: oid)
            }
            lastClassification = classification
        }

        /// 幽灵/被切方块显示框架棱线，被切块用品红棱线
        private func updateEdgeChild(of node: SCNNode, key: String, cls: SectionClass, color: Int) {
            // 棱线节点缓存，避免每 tick 按名查子节点
            let existing = edgeNodes[key]
            switch cls {
            case .behind:
                existing?.removeFromParentNode()
                edgeNodes.removeValue(forKey: key)
            case .front, .cut:
                let geometry = cls == .cut ? SharedAssets.sectionEdgeGeometry
                                           : SharedAssets.edgeGeometries[color]
                if let existing {
                    if existing.geometry !== geometry { existing.geometry = geometry }
                    if existing.parent !== node { node.addChildNode(existing) }
                } else {
                    let edge = SCNNode(geometry: geometry)
                    edge.name = "edge"
                    edge.renderingOrder = 6
                    node.addChildNode(edge)
                    edgeNodes[key] = edge
                }
            }
        }

        // MARK: 底板

        private func rebuildFloor() {
            guard let world = worldNode else { return }
            floorNode?.removeFromParentNode()
            let n = store.gridSize
            let side = CGFloat(n)
            let container = SCNNode()
            container.name = "floor-container"

            let slab = SCNBox(width: side, height: 0.12, length: side, chamferRadius: 0.03)
            let slabMat = SCNMaterial()
            slabMat.diffuse.contents = UIColor { trait in
                trait.userInterfaceStyle == .dark
                    ? UIColor(red: 0.16, green: 0.19, blue: 0.24, alpha: 1)
                    : UIColor(red: 0.82, green: 0.86, blue: 0.91, alpha: 1)
            }
            slabMat.lightingModel = .blinn
            slabMat.specular.contents = UIColor.white.withAlphaComponent(0.2)
            slab.materials = [slabMat]
            let slabNode = SCNNode(geometry: slab)
            slabNode.name = "floor"
            slabNode.position = SCNVector3(0, -0.06, 0)
            container.addChildNode(slabNode)

            // 网格线
            var vertices: [SCNVector3] = []
            var indices: [Int32] = []
            let half = Float(n) / 2
            for i in 0...n {
                let t = -half + Float(i)
                var base = Int32(vertices.count)
                vertices.append(SCNVector3(t, 0.006, -half))
                vertices.append(SCNVector3(t, 0.006, half))
                indices.append(base); indices.append(base + 1)
                base = Int32(vertices.count)
                vertices.append(SCNVector3(-half, 0.006, t))
                vertices.append(SCNVector3(half, 0.006, t))
                indices.append(base); indices.append(base + 1)
            }
            let gridGeometry = SCNGeometry(
                sources: [SCNGeometrySource(vertices: vertices)],
                elements: [SCNGeometryElement(indices: indices, primitiveType: .line)])
            let gridMat = SCNMaterial()
            gridMat.diffuse.contents = UIColor { trait in
                trait.userInterfaceStyle == .dark
                    ? UIColor(red: 0.45, green: 0.55, blue: 0.70, alpha: 0.5)
                    : UIColor(red: 0.55, green: 0.62, blue: 0.72, alpha: 0.55)
            }
            gridMat.lightingModel = .constant
            gridGeometry.materials = [gridMat]
            let gridNode = SCNNode(geometry: gridGeometry)
            gridNode.name = "floor-grid"
            container.addChildNode(gridNode)

            world.addChildNode(container)
            floorNode = container
        }

        // MARK: 截面可视化（多边形填充 + 描边 + 半透明平面）

        private func updateSectionVisuals() {
            guard let world = worldNode else { return }
            guard let plane = store.currentPlane else {
                sectionFillNode?.isHidden = true
                sectionOutlineNode?.isHidden = true
                sectionPlaneNode?.isHidden = true
                arrowNode?.isHidden = true
                return
            }

            // 逐被切方块求截面多边形，合并成一份几何（三角扇）。
            // 被切清单来自 syncObjectsAndCubes 的分类结果，不再重复分类。
            var fillVertices: [SCNVector3] = []
            var fillNormals: [SCNVector3] = []
            var fillIndices: [Int32] = []
            var outlineVertices: [SCNVector3] = []
            var outlineIndices: [Int32] = []
            let estimated = cutCubes.count * 6 + cutCurved.count * 256
            fillVertices.reserveCapacity(estimated)
            fillNormals.reserveCapacity(estimated)
            fillIndices.reserveCapacity(estimated * 2)
            outlineVertices.reserveCapacity(estimated)
            outlineIndices.reserveCapacity(estimated)

            for cut in cutCubes {
                let polygon = SectionMath.intersectionPolygon(center: cut.center,
                                                              rotation: cut.rotation,
                                                              plane: plane)
                guard polygon.count >= 3 else { continue }
                let base = Int32(fillVertices.count)
                for point in polygon {
                    // 沿法向微抬 0.003，避免与被切实体切口边缘 z-fighting
                    fillVertices.append((point + plane.normal * 0.003).scn)
                    fillNormals.append(plane.normal.scn)
                }
                for i in 1..<(polygon.count - 1) {
                    fillIndices.append(base)
                    fillIndices.append(base + Int32(i))
                    fillIndices.append(base + Int32(i + 1))
                }
                for i in 0..<polygon.count {
                    let obase = Int32(outlineVertices.count)
                    outlineVertices.append((polygon[i] + plane.normal * 0.006).scn)
                    outlineVertices.append((polygon[(i + 1) % polygon.count] + plane.normal * 0.006).scn)
                    outlineIndices.append(obase)
                    outlineIndices.append(obase + 1)
                }
            }

            // 被切曲面体实体已在 syncObjectsAndCubes 里按同一平面 CPU 裁剪
            // 曲面体截面填充（v7 解析光滑轮廓三角化，含管道环形内孔/
            // 圆环双区域）；拖动中边界段数减半保流畅，松手精细重算
            for cut in cutCurved {
                let result = CurvedSectionMath.sectionMesh(spec: cut.spec, center: cut.center,
                                                           rotation: cut.rotation,
                                                           plane: plane,
                                                           coarse: store.continuousDragActive)
                for tri in result.triangles where tri.count == 3 {
                    let base = Int32(fillVertices.count)
                    for point in tri {
                        fillVertices.append((point + plane.normal * 0.003).scn)
                        fillNormals.append(plane.normal.scn)
                    }
                    fillIndices += [base, base + 1, base + 2]
                }
                for (a, b) in result.boundary {
                    let obase = Int32(outlineVertices.count)
                    outlineVertices.append((a + plane.normal * 0.006).scn)
                    outlineVertices.append((b + plane.normal * 0.006).scn)
                    outlineIndices.append(obase)
                    outlineIndices.append(obase + 1)
                }
            }

            if fillVertices.isEmpty {
                sectionFillNode?.isHidden = true
                sectionOutlineNode?.isHidden = true
            } else {
                let fillNode = ensureNode(&sectionFillNode, name: "section-fill", in: world)
                let fillGeometry = SCNGeometry(
                    sources: [SCNGeometrySource(vertices: fillVertices),
                              SCNGeometrySource(normals: fillNormals)],
                    elements: [SCNGeometryElement(indices: fillIndices, primitiveType: .triangles)])
                fillGeometry.materials = [SharedAssets.sectionFillMaterial]
                fillNode.geometry = fillGeometry
                fillNode.renderingOrder = 8
                fillNode.isHidden = false

                let outlineNode = ensureNode(&sectionOutlineNode, name: "section-outline", in: world)
                let outlineGeometry = SCNGeometry(
                    sources: [SCNGeometrySource(vertices: outlineVertices)],
                    elements: [SCNGeometryElement(indices: outlineIndices, primitiveType: .line)])
                outlineGeometry.materials = [SharedAssets.sectionOutlineMaterial]
                outlineNode.geometry = outlineGeometry
                outlineNode.renderingOrder = 9
                outlineNode.isHidden = false
            }

            // 拖动中截面形状变化（被切块数/填充顶点数变化）触发 pathComplete 震动
            if store.continuousDragActive {
                let signature = "\(cutCubes.count)|\(cutCurved.count)|\(fillVertices.count / 3)"
                if !lastShapeSignature.isEmpty, signature != lastShapeSignature {
                    Haptics.shapeChanged(at: dragLastPoint == .zero ? nil : dragLastPoint)
                }
                lastShapeSignature = signature
            } else {
                lastShapeSignature = ""
            }

            // 半透明截面平面（可开关）
            let planeNode = ensureNode(&sectionPlaneNode, name: "section-plane", in: world)
            if store.showSectionPlane {
                let size = CGFloat(store.gridSize) * 1.7
                if let existing = planeNode.geometry as? SCNPlane,
                   abs(existing.width - size) < 0.01 {
                    // 复用
                } else {
                    let planeGeometry = SCNPlane(width: size, height: size)
                    let mat = SCNMaterial()
                    mat.diffuse.contents = UIColor.cyan.withAlphaComponent(0.13)
                    mat.isDoubleSided = true
                    mat.lightingModel = .constant
                    mat.writesToDepthBuffer = false
                    planeGeometry.materials = [mat]
                    planeNode.geometry = planeGeometry
                }
                // 平面中心取场景中心在平面上的投影
                let sceneCenter = Vec3(0, 2, 0)
                let projected = sceneCenter - plane.normal * plane.signedDistance(to: sceneCenter)
                planeNode.position = projected.scn
                planeNode.orientation = quaternion(from: .unitZ, to: plane.normal)
                planeNode.renderingOrder = 7
                planeNode.isHidden = false
            } else {
                planeNode.isHidden = true
            }
            updateArrowGizmo(plane: plane)
        }

        private func ensureNode(_ slot: inout SCNNode?, name: String, in world: SCNNode) -> SCNNode {
            if let existing = slot { return existing }
            let node = SCNNode()
            node.name = name
            world.addChildNode(node)
            slot = node
            return node
        }

        private func quaternion(from a: Vec3, to b: Vec3) -> SCNQuaternion {
            let dot = max(-1, min(1, a.dot(b)))
            if dot > 0.9999 { return SCNQuaternion(0, 0, 0, 1) }
            if dot < -0.9999 {
                return Quat(axis: .unitX, degrees: 180).scn
            }
            let axis = a.cross(b).normalized
            let degrees = acos(dot) * 180 / Double.pi
            return Quat(axis: axis, degrees: degrees).scn
        }

        // MARK: 选点标记

        private func updatePickMarkers() {
            guard let world = worldNode else { return }
            // 三点定面已完成：粉色圆球手柄（可拖旋转）替代小标记
            if store.sectionKind == .threePoint, store.pickedPoints.count >= 3,
               store.currentPlane != nil {
                markerNodes.forEach { $0.isHidden = true }
                updateHandleGizmos()
            } else {
                handleNodes.forEach { $0.isHidden = true }
            }
            let points = store.sectionHandlePoints
            while markerNodes.count < points.count {
                let marker = SCNNode(geometry: SharedAssets.markerGeometry)
                marker.name = "pick-marker"
                marker.renderingOrder = 10
                world.addChildNode(marker)
                markerNodes.append(marker)
            }
            for (i, marker) in markerNodes.enumerated() {
                if i < points.count {
                    marker.isHidden = false
                    marker.position = points[i].scn
                    if i >= lastPickCount {
                        marker.scale = SCNVector3(0.01, 0.01, 0.01)
                        let pop = SCNAction.scale(to: 1.0, duration: 0.25)
                        pop.timingMode = .easeOut
                        marker.runAction(pop)
                    }
                } else {
                    marker.isHidden = true
                }
            }
            lastPickCount = points.count

            // 已选点之间的连线（三点时为三角形轮廓）
            if points.count >= 2 {
                var vertices: [SCNVector3] = []
                var indices: [Int32] = []
                let pairs: [(Int, Int)] = points.count == 2
                    ? [(0, 1)]
                    : [(0, 1), (1, 2), (2, 0)]
                for (a, b) in pairs {
                    let base = Int32(vertices.count)
                    vertices.append(points[a].scn)
                    vertices.append(points[b].scn)
                    indices.append(base)
                    indices.append(base + 1)
                }
                let geometry = SCNGeometry(
                    sources: [SCNGeometrySource(vertices: vertices)],
                    elements: [SCNGeometryElement(indices: indices, primitiveType: .line)])
                geometry.materials = [SharedAssets.pickLineMaterial]
                let lineNode = ensureNode(&pickLineNode, name: "pick-lines", in: world)
                lineNode.geometry = geometry
                lineNode.renderingOrder = 10
                lineNode.isHidden = false
            } else {
                pickLineNode?.isHidden = true
            }
        }
    }
}

// MARK: - v6 截面 gizmo（圆球拖转 / 箭头拖移 / 自动收起 / Pencil 悬停预览）

extension CubeSceneView.Coordinator {

    /// 相机距离决定的手柄基础缩放（保持屏幕尺寸大致恒定）
    private var gizmoBaseScale: Float {
        guard let cameraNode else { return 1 }
        let p = cameraNode.presentation.position
        let dist = sqrt(p.x * p.x + p.y * p.y + p.z * p.z)
        return min(1.7, max(0.75, dist / 17))
    }

    private func gizmoMaterial(color: UIColor, alpha: CGFloat = 1) -> SCNMaterial {
        let mat = SCNMaterial()
        mat.diffuse.contents = color.withAlphaComponent(alpha)
        mat.emission.contents = color.withAlphaComponent(0.55)
        mat.lightingModel = .constant
        mat.readsFromDepthBuffer = false // 穿透显示，不被方块挡住
        mat.writesToDepthBuffer = false
        return mat
    }

    /// 三个粉色圆球手柄（白环、穿透显示），位置随旋转角更新
    func updateHandleGizmos() {
        guard let world = worldNode else { return }
        while handleNodes.count < 3 {
            let group = SCNNode()
            group.name = "section-handle"
            group.renderingOrder = 20
            let sphere = SCNSphere(radius: 0.17)
            sphere.segmentCount = 32
            sphere.materials = [gizmoMaterial(color: Palette.pickMarker)]
            let sphereNode = SCNNode(geometry: sphere)
            sphereNode.name = "handle-sphere"
            sphereNode.renderingOrder = 20
            group.addChildNode(sphereNode)
            let ring = SCNTorus(ringRadius: 0.24, pipeRadius: 0.022)
            ring.ringSegmentCount = 48
            ring.pipeSegmentCount = 12
            ring.materials = [gizmoMaterial(color: .white)]
            let ringNode = SCNNode(geometry: ring)
            ringNode.name = "handle-ring"
            ringNode.renderingOrder = 21
            ringNode.constraints = [SCNBillboardConstraint()]
            group.addChildNode(ringNode)
            world.addChildNode(group)
            handleNodes.append(group)
        }
        let points = store.sectionHandlePoints
        for (i, node) in handleNodes.enumerated() {
            guard i < points.count else { node.isHidden = true; continue }
            node.isHidden = false
            node.position = points[i].scn
        }
        applyHandleAppearance(animated: false)
    }

    /// 截面中心双向箭头（沿法线，Fusion 360 式）：拖移平移、单击翻转
    func updateArrowGizmo(plane: Plane) {
        guard let world = worldNode else { return }
        if arrowNode == nil {
            let group = SCNNode()
            group.name = "section-arrow"
            group.renderingOrder = 20
            let orange = UIColor(red: 1, green: 0.45, blue: 0.05, alpha: 1)
            let shaft = SCNCylinder(radius: 0.045, height: 2.3)
            shaft.radialSegmentCount = 20
            shaft.materials = [gizmoMaterial(color: orange)]
            let shaftNode = SCNNode(geometry: shaft)
            shaftNode.renderingOrder = 20
            group.addChildNode(shaftNode)
            for sign in [1.0, -1.0] {
                let cone = SCNCone(topRadius: 0, bottomRadius: 0.15, height: 0.44)
                cone.radialSegmentCount = 24
                cone.materials = [gizmoMaterial(color: orange)]
                let coneNode = SCNNode(geometry: cone)
                coneNode.name = "arrow-cone"
                coneNode.renderingOrder = 20
                coneNode.position = SCNVector3(0, Float(sign * 1.36), 0)
                if sign < 0 {
                    coneNode.orientation = Quat(axis: .unitX, degrees: 180).scn
                }
                group.addChildNode(coneNode)
            }
            world.addChildNode(group)
            arrowNode = group
        }
        guard let arrowNode = self.arrowNode else { return }
        let sceneCenter = Vec3(0, 2, 0)
        let center = sceneCenter - plane.normal * plane.signedDistance(to: sceneCenter)
        arrowNode.position = center.scn
        arrowNode.orientation = quaternion(from: .unitY, to: plane.normal)
        arrowNode.isHidden = store.assemblyActive
        applyHandleAppearance(animated: false)
    }

    /// 唤醒/收起外观：醒=大圆球不透明；睡=小圆点半透明不挡看图。
    /// 停手 2.5 秒后 0.6 秒缓动收起（wakeHandles 重置计时）。
    func applyHandleAppearance(animated: Bool) {
        let base = gizmoBaseScale
        let draggingIndex: Int? = {
            if case .rotateHandle(let i) = dragKind { return i }
            return nil
        }()
        let apply = {
            for (i, node) in self.handleNodes.enumerated() where !node.isHidden {
                let isDragging = draggingIndex == i
                let scale = base * (isDragging ? 1.4 : (self.handlesAwake ? 1.0 : 0.38))
                node.scale = SCNVector3(scale, scale, scale)
                node.opacity = self.handlesAwake || isDragging ? 1 : 0.45
                if let sphereNode = node.childNode(withName: "handle-sphere", recursively: false) {
                    sphereNode.geometry?.materials = [self.gizmoMaterial(
                        color: isDragging
                            ? UIColor(red: 1, green: 0.45, blue: 0.05, alpha: 1)
                            : Palette.pickMarker)]
                }
            }
            if let arrowNode = self.arrowNode, !arrowNode.isHidden {
                let isDraggingArrow: Bool = {
                    if case .arrow = self.dragKind { return true }
                    return false
                }()
                let scale = base * (isDraggingArrow ? 1.18 : (self.handlesAwake ? 1.0 : 0.55))
                arrowNode.scale = SCNVector3(scale, scale, scale)
                arrowNode.opacity = self.handlesAwake || isDraggingArrow ? 1 : 0.35
            }
        }
        if animated {
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0.6
            SCNTransaction.animationTimingFunction =
                CAMediaTimingFunction(name: .easeInEaseOut)
            apply()
            SCNTransaction.commit()
        } else {
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0
            apply()
            SCNTransaction.commit()
        }
        sceneView?.setNeedsDisplay()
    }

    /// 唤醒手柄并重置 2.5 秒收起计时（建立/拖动/松手/拖滑杆/触碰悬停）
    func wakeHandles() {
        let wasAwake = handlesAwake
        handlesAwake = true
        collapseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.dragKind == nil else { return }
            self.handlesAwake = false
            self.applyHandleAppearance(animated: true)
        }
        collapseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
        if !wasAwake { applyHandleAppearance(animated: true) }
    }

    // MARK: 屏幕投影与命中（48pt 触控半径，视觉收起后命中区不变）

    private func project(_ point: Vec3) -> CGPoint? {
        guard let view = sceneView else { return nil }
        let projected = view.projectPoint(point.scn)
        guard projected.z < 1 else { return nil }
        return CGPoint(x: CGFloat(projected.x), y: CGFloat(projected.y))
    }

    /// 每世界单位对应的屏幕像素（在该点附近估算）
    private func pixelsPerUnit(at point: Vec3, direction: Vec3) -> Double {
        guard let a = project(point), let b = project(point + direction) else { return 40 }
        return max(8, hypot(Double(b.x - a.x), Double(b.y - a.y)))
    }

    private func nearestHandle(at location: CGPoint) -> Int? {
        guard store.sectionKind == .threePoint, store.pickedPoints.count >= 3,
              store.currentPlane != nil else { return nil }
        var best: (index: Int, distance: CGFloat)?
        for (i, point) in store.sectionHandlePoints.enumerated() {
            guard let screen = project(point) else { continue }
            let d = hypot(location.x - screen.x, location.y - screen.y)
            if d <= 48, best == nil || d < best!.distance { best = (i, d) }
        }
        return best?.index
    }

    private func arrowHit(at location: CGPoint) -> Bool {
        guard let plane = store.currentPlane, !store.assemblyActive else { return false }
        let sceneCenter = Vec3(0, 2, 0)
        let center = sceneCenter - plane.normal * plane.signedDistance(to: sceneCenter)
        guard let a = project(center - plane.normal * 1.55),
              let b = project(center + plane.normal * 1.55) else { return false }
        // 点到线段距离
        let abx = b.x - a.x, aby = b.y - a.y
        let length2 = abx * abx + aby * aby
        let t = length2 > 0
            ? min(1, max(0, ((location.x - a.x) * abx + (location.y - a.y) * aby) / length2))
            : 0
        let closest = CGPoint(x: a.x + abx * t, y: a.y + aby * t)
        return hypot(location.x - closest.x, location.y - closest.y) <= 48
    }

    // MARK: 拖拽（拖球绕另两点旋转 / 拖箭头沿法线平移）

    func beginHandleTouch(at location: CGPoint) -> Bool {
        guard !store.assemblyActive, store.currentPlane != nil else { return false }
        if let index = nearestHandle(at: location) {
            store.setSectionDragIndex(index)
            dragKind = .rotateHandle(index)
        } else if arrowHit(at: location) {
            dragKind = .arrow
        } else {
            return false
        }
        dragStartPoint = location
        dragLastPoint = location
        dragStartRotation = store.sectionRotation
        dragStartOffset = store.sectionOffset
        dragSnapped = false
        sceneView?.allowsCameraControl = false // 拖手柄时锁定视角
        store.beginContinuousDrag()
        wakeHandles()
        applyHandleAppearance(animated: false)
        return true
    }

    func moveHandleTouch(to location: CGPoint) {
        guard let dragKind else { return }
        let delta = CGPoint(x: location.x - dragStartPoint.x,
                            y: location.y - dragStartPoint.y)
        switch dragKind {
        case .rotateHandle:
            moveRotateDrag(delta: delta, at: location)
        case .arrow:
            moveArrowDrag(delta: delta, at: location)
        }
        dragLastPoint = location
    }

    private func moveRotateDrag(delta: CGPoint, at location: CGPoint) {
        let points = store.sectionHandlePoints
        guard store.sectionDragIndex < points.count else { return }
        let (a, b) = store.sectionAxisPoints
        let axis = (b - a).normalized
        let p = store.pickedPoints[store.sectionDragIndex]
        let proj = a + axis * (p - a).dot(axis)
        let radius = max(0.35, (p - proj).length)
        // 切线方向（被拖点绕轴运动方向，取起始姿态）
        let startPoint = proj + (p - proj).rotated(
            around: axis, angle: dragStartRotation * Double.pi / 180)
        let tangent = axis.cross((startPoint - proj).normalized).normalized
        guard let screenA = project(startPoint),
              let screenB = project(startPoint + tangent) else { return }
        let tangentScreen = CGPoint(x: screenB.x - screenA.x, y: screenB.y - screenA.y)
        let tangentLength = max(6, hypot(tangentScreen.x, tangentScreen.y))
        // 屏幕位移投影到切线方向 -> 弧长 -> 角度
        let alongTangent = (Double(delta.x) * Double(tangentScreen.x)
                            + Double(delta.y) * Double(tangentScreen.y)) / Double(tangentLength)
        let pixelsPerWorld = tangentLength // 切线为单位向量，投影长即 px/单位
        var angle = dragStartRotation + (alongTangent / Double(pixelsPerWorld))
            / radius * 180 / Double.pi
        angle = min(180, max(-180, angle))

        // 吸附：每 15°（±3° 内）+ 法线对齐坐标轴（±4° 内微调对齐）
        var snapped = false
        let nearest15 = (angle / 15).rounded() * 15
        if abs(angle - nearest15) <= 3 {
            angle = nearest15
            snapped = true
        } else if let aligned = axisAlignedAngle(near: angle) {
            angle = aligned
            snapped = true
        }
        if snapped && !dragSnapped { Haptics.alignment(at: location) }
        dragSnapped = snapped
        store.sectionRotation = angle
        let readout = "绕另两点旋转 \(Int(angle.rounded()))°\(snapped ? " · 已吸附" : "")"
        if store.sectionDragReadout != readout { store.sectionDragReadout = readout }
    }

    /// 在 angle ±5° 内找使截面法线最接近坐标轴的角度（差 <4° 才吸附）
    private func axisAlignedAngle(near angle: Double) -> Double? {
        guard let basePlane = baseThreePointPlane() else { return nil }
        let (a, b) = store.sectionAxisPoints
        let axis = (b - a).normalized
        var best: (angle: Double, alignment: Double)?
        var candidate = angle - 5
        while candidate <= angle + 5 {
            let n = basePlane.normal.rotated(
                around: axis, angle: candidate * Double.pi / 180).normalized
            let alignment = max(abs(n.x), abs(n.y), abs(n.z))
            if best == nil || alignment > best!.alignment {
                best = (candidate, alignment)
            }
            candidate += 0.5
        }
        guard let best, best.alignment > cos(4 * Double.pi / 180) else { return nil }
        return best.angle
    }

    private func baseThreePointPlane() -> Plane? {
        guard store.pickedPoints.count >= 3 else { return nil }
        let a = store.pickedPoints[0], b = store.pickedPoints[1], c = store.pickedPoints[2]
        let n = (b - a).cross(c - a)
        guard n.length > 1e-6 else { return nil }
        return Plane(normal: n.normalized, point: a)
    }

    private func moveArrowDrag(delta: CGPoint, at location: CGPoint) {
        guard let plane = store.currentPlane else { return }
        let sceneCenter = Vec3(0, 2, 0)
        let center = sceneCenter - plane.normal * plane.signedDistance(to: sceneCenter)
        guard let screenA = project(center),
              let screenB = project(center + plane.normal) else { return }
        let normalScreen = CGPoint(x: screenB.x - screenA.x, y: screenB.y - screenA.y)
        let normalLength = max(6, hypot(normalScreen.x, normalScreen.y))
        let alongNormal = (Double(delta.x) * Double(normalScreen.x)
                           + Double(delta.y) * Double(normalScreen.y)) / Double(normalLength)
        var offset = dragStartOffset + alongNormal / Double(normalLength)
        offset = min(6, max(-6, offset))
        // 吸附到半格层面对齐位置（±0.09 内）
        var snapped = false
        let nearestHalf = (offset * 2).rounded() / 2
        if abs(offset - nearestHalf) <= 0.09 {
            offset = nearestHalf
            snapped = true
        }
        if snapped && !dragSnapped { Haptics.alignment(at: location) }
        dragSnapped = snapped
        store.sectionOffset = offset
        let readout = String(format: "截面平移 %+.2f%@", offset, snapped ? " · 已吸附" : "")
        if store.sectionDragReadout != readout { store.sectionDragReadout = readout }
    }

    func endHandleTouch(at location: CGPoint, cancelled: Bool) {
        let moved = hypot(location.x - dragStartPoint.x, location.y - dragStartPoint.y)
        let wasArrow: Bool = {
            if case .arrow = dragKind { return true }
            return false
        }()
        dragKind = nil
        sceneView?.allowsCameraControl = true
        store.endContinuousDrag()
        store.sectionDragReadout = ""
        wakeHandles() // 松手后保持大圆球，2.5 秒再收起
        applyHandleAppearance(animated: false)
        if wasArrow && !cancelled && moved < 8 {
            // 单击箭头：翻转保留侧（Fusion 式），并抑制随后的 tap 选对象
            suppressNextTap = true
            store.flipSide.toggle()
            store.toast = "已翻转保留侧"
            Haptics.alignment(at: location)
        } else if !cancelled && moved >= 8 {
            Haptics.shapeChanged(at: location)
        }
    }

    // MARK: Pencil 悬停（唤醒手柄 + 落点/选点预览）

    @objc func handleHover(_ gesture: UIHoverGestureRecognizer) {
        guard let view = sceneView, !store.assemblyActive else {
            previewNode?.isHidden = true
            return
        }
        switch gesture.state {
        case .began, .changed:
            let location = gesture.location(in: view)
            if nearestHandle(at: location) != nil || arrowHit(at: location) {
                wakeHandles()
            }
            updateHoverPreview(at: location)
        default:
            previewNode?.isHidden = true
        }
    }

    private func updateHoverPreview(at location: CGPoint) {
        guard let view = sceneView, let world = worldNode else { return }
        guard store.mode == .add || store.mode == .sectionPick else {
            previewNode?.isHidden = true
            return
        }
        let hits = view.hitTest(location,
                                options: [.searchMode: SCNHitTestSearchMode.all.rawValue])
        var previewCenter: Vec3?
        var previewOrientation = SCNQuaternion(0, 0, 0, 1)
        var isPickPreview = false
        for hit in hits {
            guard let name = hit.node.name else { continue }
            let point = Vec3(Double(hit.worldCoordinates.x),
                             Double(hit.worldCoordinates.y),
                             Double(hit.worldCoordinates.z))
            let normal = Vec3(Double(hit.worldNormal.x),
                              Double(hit.worldNormal.y),
                              Double(hit.worldNormal.z))
            if name.hasPrefix("cube:") {
                let parts = name.split(separator: ":")
                if parts.count == 3,
                   let oid = UUID(uuidString: String(parts[1])),
                   let bid = UUID(uuidString: String(parts[2])),
                   let object = store.object(id: oid),
                   let block = object.blocks.first(where: { $0.id == bid }) {
                    if store.mode == .sectionPick {
                        previewCenter = Vec3((point.x * 2).rounded() / 2,
                                             (point.y * 2).rounded() / 2,
                                             (point.z * 2).rounded() / 2)
                        isPickPreview = true
                    } else if let selected = store.selectedObject, selected.isEmpty {
                        let ax = abs(normal.x), ay = abs(normal.y), az = abs(normal.z)
                        let step: Vec3
                        if ax >= ay && ax >= az { step = Vec3(normal.x >= 0 ? 1 : -1, 0, 0) }
                        else if ay >= az { step = Vec3(0, normal.y >= 0 ? 1 : -1, 0) }
                        else { step = Vec3(0, 0, normal.z >= 0 ? 1 : -1) }
                        previewCenter = store.worldCenter(object: object, block: block) + step
                    } else {
                        let local = object.rotation.applyTranspose(normal)
                        let ax = abs(local.x), ay = abs(local.y), az = abs(local.z)
                        var d = Vec3.zero
                        if ax >= ay && ax >= az { d = Vec3(local.x >= 0 ? 1 : -1, 0, 0) }
                        else if ay >= az { d = Vec3(0, local.y >= 0 ? 1 : -1, 0) }
                        else { d = Vec3(0, 0, local.z >= 0 ? 1 : -1) }
                        previewCenter = store.worldCenter(object: object, block: block)
                            + object.rotation.apply(d)
                        previewOrientation = Quat.eulerDegrees(object.euler).scn
                    }
                }
                break
            } else if name == "floor" {
                let n = Double(store.gridSize)
                let cellX = min(max(Int(floor(point.x + n / 2)), 0), store.gridSize - 1)
                let cellZ = min(max(Int(floor(point.z + n / 2)), 0), store.gridSize - 1)
                if store.mode == .sectionPick {
                    previewCenter = Vec3((point.x * 2).rounded() / 2, 0,
                                         (point.z * 2).rounded() / 2)
                    isPickPreview = true
                } else if let selected = store.selectedObject, !selected.isCurved {
                    if selected.isEmpty {
                        previewCenter = Vec3(Double(cellX) - n / 2 + 0.5, 0.5,
                                             Double(cellZ) - n / 2 + 0.5)
                    } else {
                        let localX = cellX - Int(selected.offset.x.rounded())
                        let localZ = cellZ - Int(selected.offset.z.rounded())
                        let topY = selected.blocks
                            .filter { $0.x == localX && $0.z == localZ }
                            .map { $0.y }.max() ?? -1
                        previewCenter = Vec3(Double(cellX) - n / 2 + 0.5,
                                             Double(topY) + 1.5,
                                             Double(cellZ) - n / 2 + 0.5)
                    }
                }
                break
            }
        }
        guard let previewCenter else {
            previewNode?.isHidden = true
            return
        }
        if previewNode == nil {
            let node = SCNNode()
            node.name = "hover-preview"
            node.renderingOrder = 15
            world.addChildNode(node)
            previewNode = node
        }
        guard let previewNode = self.previewNode else { return }
        if isPickPreview {
            let sphere = SCNSphere(radius: 0.13)
            sphere.segmentCount = 24
            let mat = SCNMaterial()
            mat.diffuse.contents = Palette.pickMarker.withAlphaComponent(0.55)
            mat.lightingModel = .constant
            mat.readsFromDepthBuffer = false
            mat.writesToDepthBuffer = false
            sphere.materials = [mat]
            previewNode.geometry = sphere
            previewNode.orientation = SCNQuaternion(0, 0, 0, 1)
        } else {
            let box = SCNBox(width: 0.99, height: 0.99, length: 0.99, chamferRadius: 0.02)
            let mat = SCNMaterial()
            mat.diffuse.contents = Palette.uiColor(store.selectedColor)
                .withAlphaComponent(0.38)
            mat.emission.contents = Palette.uiColor(store.selectedColor)
                .withAlphaComponent(0.25)
            mat.lightingModel = .constant
            mat.writesToDepthBuffer = false
            box.materials = [mat]
            previewNode.geometry = box
            previewNode.orientation = previewOrientation
        }
        previewNode.position = previewCenter.scn
        previewNode.isHidden = false
        view.setNeedsDisplay()
    }
}


extension UIColor {
    func darker(by factor: CGFloat) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return UIColor(red: r * (1 - factor), green: g * (1 - factor),
                       blue: b * (1 - factor), alpha: a)
    }
}
