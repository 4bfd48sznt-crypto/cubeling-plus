import SwiftUI
import SceneKit
import UIKit

/// 轻触觉反馈（添加/删除/选点/锁定等关键动作）
enum Haptics {
    static func tap() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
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

    func makeCoordinator() -> Coordinator { Coordinator(store: store) }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = false
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.preferredFramesPerSecond = 60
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

        context.coordinator.sync(force: true)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.store = store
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

        enum Style { case normal, selected, ghost }

        private static func makeBox(color: Int, style: Style) -> SCNBox {
            // 边长 0.99 + 倒角 0.02：几乎无缝贴合，棱边仍能接住高光
            let box = SCNBox(width: 0.99, height: 0.99, length: 0.99, chamferRadius: 0.02)
            let mat = SCNMaterial()
            mat.diffuse.contents = faceTexture(color: Palette.uiColor(color))
            mat.lightingModel = .blinn
            mat.specular.contents = UIColor.white.withAlphaComponent(0.35)
            mat.shininess = 0.4
            switch style {
            case .normal:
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

        // MARK: 手势（模式分离，防误触）

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = sceneView else { return }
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
                } else if name == "floor", floorPoint == nil {
                    floorPoint = Vec3(Double(hit.worldCoordinates.x),
                                      Double(hit.worldCoordinates.y),
                                      Double(hit.worldCoordinates.z))
                }
            }
            // 编辑类操作优先命中实体块（穿过幽灵框架点到后面的实体）
            let solidHit = cubeHits.first { lastClassification[$0.key] != .front && lastClassification[$0.key] != .cut }
            let editHit = solidHit ?? cubeHits.first

            switch store.mode {
            case .view:
                // 只选中对象，绝不改模型
                if let hit = editHit {
                    store.selectObject(id: hit.objectID)
                    Haptics.tap()
                }
            case .add:
                if let hit = editHit, let object = store.object(id: hit.objectID),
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
                }
            case .paint:
                if let hit = editHit {
                    store.paintBlock(objectID: hit.objectID, blockID: hit.blockID)
                    Haptics.tap()
                }
            case .sectionPick:
                // 选点取最近的命中表面（幽灵框架的表面点同样有效）
                if let hit = cubeHits.first {
                    store.addPickedPoint(hit.worldPoint)
                    Haptics.tap()
                } else if let point = floorPoint {
                    store.addPickedPoint(Vec3(point.x, 0, point.z))
                    Haptics.tap()
                }
            }
        }

        // MARK: 同步（增量 + 补间动画）

        func sync(force: Bool) {
            guard worldNode != nil else { return }
            if !force && store.revision == lastRevision { return }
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

            updateSectionVisuals()
            updatePickMarkers()
            sceneView?.setNeedsDisplay()
        }

        private func key(objectID: UUID, blockID: UUID) -> String {
            "\(objectID.uuidString):\(blockID.uuidString)"
        }

        private func syncObjectsAndCubes(animateNew: Bool) {
            guard let world = worldNode else { return }
            let plane = store.currentPlane
            var seenObjects = Set<UUID>()
            var seenCubes = Set<String>()
            var classification: [String: SectionClass] = [:]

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
                    updateEdgeChild(of: node, cls: cls, color: color)
                }
            }

            // 删除消失的方块（缩小淡出动画）
            for (k, node) in cubeNodes where !seenCubes.contains(k) {
                cubeNodes.removeValue(forKey: k)
                nodeStyles.removeValue(forKey: k)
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
            // 删除消失的对象
            for (oid, node) in objectNodes where !seenObjects.contains(oid) {
                // 其方块已在上面走消失动画时，对象节点等动画完再移除
                let hasDying = dyingNodes.keys.contains { $0.hasPrefix(oid.uuidString) }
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
        private func updateEdgeChild(of node: SCNNode, cls: SectionClass, color: Int) {
            let existing = node.childNode(withName: "edge", recursively: false)
            switch cls {
            case .behind:
                existing?.removeFromParentNode()
            case .front, .cut:
                let geometry = cls == .cut ? SharedAssets.sectionEdgeGeometry
                                           : SharedAssets.edgeGeometries[color]
                if let existing {
                    if existing.geometry !== geometry { existing.geometry = geometry }
                } else {
                    let edge = SCNNode(geometry: geometry)
                    edge.name = "edge"
                    edge.renderingOrder = 6
                    node.addChildNode(edge)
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
                return
            }

            // 逐被切方块求截面多边形，合并成一份几何（三角扇）
            var fillVertices: [SCNVector3] = []
            var fillNormals: [SCNVector3] = []
            var fillIndices: [Int32] = []
            var outlineVertices: [SCNVector3] = []
            var outlineIndices: [Int32] = []

            for object in store.objects {
                let centers = store.worldCenters(object: object)
                for center in centers {
                    guard SectionMath.classify(center: center, rotation: object.rotation, plane: plane) == .cut
                    else { continue }
                    let polygon = SectionMath.intersectionPolygon(center: center,
                                                                  rotation: object.rotation,
                                                                  plane: plane)
                    guard polygon.count >= 3 else { continue }
                    let base = Int32(fillVertices.count)
                    for p in polygon {
                        fillVertices.append(p.scn)
                        fillNormals.append(plane.normal.scn)
                    }
                    for i in 1..<(polygon.count - 1) {
                        fillIndices.append(base)
                        fillIndices.append(base + Int32(i))
                        fillIndices.append(base + Int32(i + 1))
                    }
                    for i in 0..<polygon.count {
                        let obase = Int32(outlineVertices.count)
                        outlineVertices.append(polygon[i].scn)
                        outlineVertices.append(polygon[(i + 1) % polygon.count].scn)
                        outlineIndices.append(obase)
                        outlineIndices.append(obase + 1)
                    }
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
                let fillMat = SCNMaterial()
                fillMat.diffuse.contents = Palette.sectionFill
                fillMat.emission.contents = Palette.sectionFill.withAlphaComponent(0.45)
                fillMat.isDoubleSided = true
                fillMat.lightingModel = .constant
                fillGeometry.materials = [fillMat]
                fillNode.geometry = fillGeometry
                fillNode.renderingOrder = 8
                fillNode.isHidden = false

                let outlineNode = ensureNode(&sectionOutlineNode, name: "section-outline", in: world)
                let outlineGeometry = SCNGeometry(
                    sources: [SCNGeometrySource(vertices: outlineVertices)],
                    elements: [SCNGeometryElement(indices: outlineIndices, primitiveType: .line)])
                let outlineMat = SCNMaterial()
                outlineMat.diffuse.contents = UIColor.white
                outlineMat.lightingModel = .constant
                outlineGeometry.materials = [outlineMat]
                outlineNode.geometry = outlineGeometry
                outlineNode.renderingOrder = 9
                outlineNode.isHidden = false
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
            let points = store.pickedPoints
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
                let mat = SCNMaterial()
                mat.diffuse.contents = Palette.pickMarker
                mat.lightingModel = .constant
                geometry.materials = [mat]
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

extension UIColor {
    func darker(by factor: CGFloat) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return UIColor(red: r * (1 - factor), green: g * (1 - factor),
                       blue: b * (1 - factor), alpha: a)
    }
}
