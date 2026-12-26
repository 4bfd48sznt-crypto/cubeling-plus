import SwiftUI
import SceneKit
import UIKit

/// 3D 搭建视图：SceneKit 渲染 + 点按加块/删块/改色 + 截面可视化。
///
/// 性能设计（流畅硬指标）：
/// - 共享几何体：所有立方体共用预创建的 SCNBox 几何（按颜色/状态共 30 份），
///   材质按颜色缓存复用，不逐块创建几何与材质；底板砖、线框、截面贴片同样共享。
/// - 节点增量同步：块集合变化时只增删/换几何对应节点，不重建整个场景树；
///   相机节点常驻，旋转缩放走 SceneKit 原生相机控制（GPU 变换，零 CPU 开销）。
/// - 截面滑杆拖动只调用 applySection()：逐块改 isHidden / opacity / 几何引用
///   与截面平面位置，O(块数) 的轻量属性更新；位置量化到 0.05 合并重复更新。
/// - 关阴影、抗锯齿关闭、目标 60fps、非连续渲染（静止时不耗电重绘）。
/// - SwiftUI 侧用 UIViewRepresentable 隔离，状态变化只触发 updateUIView 的增量同步。
///
/// 截面原理（逐块显隐 + 截面贴片，不用 GPU 裁剪平面）：
/// - 截面位置 p 以立方体边长为单位（0...N，步进 0.25）；
/// - 保留侧块正常显示，另一侧按选择隐藏或半透明；
/// - 被切到的块（坐标区间包含 p）叠加品红线框，并在截面平面处贴剖面线贴片，
///   贴片即肉眼看到的“截面”；截面平面以半透明青色大平面示意。
/// 限制：块是离散的，不会真把块切成两半几何体；p 停在整数时无块被切，
/// 效果等同逐层/逐列剥离。
struct CubeSceneView: UIViewRepresentable {
    @ObservedObject var store: StructureStore
    var isometricRequest: Int

    func makeCoordinator() -> Coordinator { Coordinator(store: store) }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = false
        view.backgroundColor = .clear
        view.antialiasingMode = .none                 // 关抗锯齿保帧率，块面平整无锯齿感
        view.preferredFramesPerSecond = 60
        view.rendersContinuously = false               // 静止不重绘，交互时 SceneKit 自动渲染
        view.isJitteringEnabled = false

        let scene = SCNScene()
        view.scene = scene

        let cameraNode = SCNNode()
        cameraNode.camera = SCNCamera()
        cameraNode.camera?.zNear = 0.1
        cameraNode.camera?.zFar = 200
        cameraNode.position = SCNVector3(11, 10, 11)
        cameraNode.look(at: SCNVector3(0, 1.5, 0))
        scene.rootNode.addChildNode(cameraNode)
        view.pointOfView = cameraNode
        context.coordinator.cameraNode = cameraNode

        let light = SCNNode()
        light.light = SCNLight()
        light.light?.type = .directional
        light.light?.intensity = 900
        light.light?.castsShadow = false               // 无阴影，省一整遍渲染
        light.position = SCNVector3(8, 14, 6)
        light.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(light)

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 500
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

        let longPress = UILongPressGestureRecognizer(target: context.coordinator,
                                                     action: #selector(Coordinator.handleLongPress(_:)))
        longPress.minimumPressDuration = 0.45
        longPress.delegate = context.coordinator
        view.addGestureRecognizer(longPress)

        context.coordinator.syncAll()
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.store = store
        context.coordinator.syncIfNeeded()
        if context.coordinator.lastIsometricRequest != isometricRequest {
            context.coordinator.lastIsometricRequest = isometricRequest
            context.coordinator.moveCameraToIsometric()
        }
    }

    // MARK: - 共享几何/材质缓存

    enum SharedAssets {
        /// 每种颜色三份几何：正常 / 半透明 / 被切高亮
        static let normalGeometries: [SCNBox] = (0..<Palette.count).map { makeBox(color: $0, style: .normal) }
        static let translucentGeometries: [SCNBox] = (0..<Palette.count).map { makeBox(color: $0, style: .translucent) }
        static let cutGeometries: [SCNBox] = (0..<Palette.count).map { makeBox(color: $0, style: .cut) }

        enum Style { case normal, translucent, cut }

        private static func makeBox(color: Int, style: Style) -> SCNBox {
            let box = SCNBox(width: 0.96, height: 0.96, length: 0.96, chamferRadius: 0.04)
            let mat = SCNMaterial()
            mat.diffuse.contents = Palette.uiColor(color)
            mat.lightingModel = .lambert
            switch style {
            case .normal:
                break
            case .translucent:
                mat.transparency = 0.16
            case .cut:
                mat.emission.contents = Palette.sectionHighlight.withAlphaComponent(0.35)
            }
            box.materials = [mat]
            return box
        }

        static let wireGeometry: SCNBox = {
            let box = SCNBox(width: 1.0, height: 1.0, length: 1.0, chamferRadius: 0)
            let mat = SCNMaterial()
            mat.diffuse.contents = Palette.sectionHighlight
            mat.fillMode = .lines
            mat.lightingModel = .constant
            box.materials = [mat]
            return box
        }()

        static let capGeometry: SCNPlane = {
            let plane = SCNPlane(width: 0.96, height: 0.96)
            let mat = SCNMaterial()
            mat.diffuse.contents = hatchImage()
            mat.isDoubleSided = true
            mat.lightingModel = .constant
            plane.materials = [mat]
            return plane
        }()

        static let floorGeometries: [SCNBox] = [false, true].map { dark in
            let tile = SCNBox(width: 0.98, height: 0.08, length: 0.98, chamferRadius: 0.01)
            let mat = SCNMaterial()
            mat.diffuse.contents = dark
                ? UIColor(red: 0.72, green: 0.77, blue: 0.84, alpha: 1)
                : UIColor(red: 0.84, green: 0.87, blue: 0.91, alpha: 1)
            mat.lightingModel = .lambert
            tile.materials = [mat]
            return tile
        }

        private static func hatchImage() -> UIImage {
            let size = CGSize(width: 128, height: 128)
            return UIGraphicsImageRenderer(size: size).image { ctx in
                Palette.sectionHighlight.setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                UIColor.white.setStroke()
                ctx.cgContext.setLineWidth(5)
                var offset: CGFloat = -size.height
                while offset < size.width {
                    ctx.cgContext.move(to: CGPoint(x: offset, y: size.height))
                    ctx.cgContext.addLine(to: CGPoint(x: offset + size.height, y: 0))
                    ctx.cgContext.strokePath()
                    offset += 22
                }
            }
        }
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var store: StructureStore
        weak var sceneView: SCNView?
        weak var worldNode: SCNNode?
        weak var cameraNode: SCNNode?
        var lastIsometricRequest: Int = 0

        private var cubeNodes: [UUID: SCNNode] = [:]
        private var floorNode: SCNNode?
        private var sectionPlaneNode: SCNNode?
        private var lastBlocks: [CubeBlock] = []
        private var lastGridSize: Int = -1
        private var lastSectionKey: String = ""

        init(store: StructureStore) { self.store = store }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        func moveCameraToIsometric() {
            guard let cameraNode else { return }
            let d = Float(store.gridSize) * 1.3
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0.55
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            cameraNode.position = SCNVector3(d, d * 0.82, d)
            cameraNode.look(at: SCNVector3(0, 1.2, 0))
            SCNTransaction.commit()
            sceneView?.setNeedsDisplay()
        }

        // MARK: 手势

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = sceneView else { return }
            let point = gesture.location(in: view)
            let hits = view.hitTest(point, options: [.searchMode: SCNHitTestSearchMode.all.rawValue])
            for hit in hits {
                if let name = hit.node.name, name.hasPrefix("cube:"),
                   let id = UUID(uuidString: String(name.dropFirst(5))),
                   let block = store.blocks.first(where: { $0.id == id }),
                   !hit.node.isHidden {
                    switch store.mode {
                    case .build: store.addBlock(above: block)
                    case .paint: store.paintBlock(id: id)
                    case .erase: store.removeBlock(id: id)
                    }
                    return
                }
            }
            for hit in hits {
                if let name = hit.node.name, name.hasPrefix("floor:") {
                    let parts = name.split(separator: ":")
                    if parts.count == 3, let x = Int(parts[1]), let z = Int(parts[2]),
                       store.mode == .build {
                        store.addBlock(atX: x, z: z)
                    }
                    return
                }
            }
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began, let view = sceneView else { return }
            let hits = view.hitTest(gesture.location(in: view), options: nil)
            for hit in hits {
                if let name = hit.node.name, name.hasPrefix("cube:"),
                   let id = UUID(uuidString: String(name.dropFirst(5))), !hit.node.isHidden {
                    store.removeBlock(id: id)
                    return
                }
            }
        }

        // MARK: 增量同步

        func syncAll() {
            lastBlocks = []
            lastGridSize = -1
            lastSectionKey = ""
            syncIfNeeded()
        }

        func syncIfNeeded() {
            guard worldNode != nil else { return }
            if store.gridSize != lastGridSize {
                rebuildFloor()
                lastGridSize = store.gridSize
                // 底板尺寸变了，块位置需重算：强制全量同步节点位置
                for (id, node) in cubeNodes {
                    if let block = store.blocks.first(where: { $0.id == id }) {
                        node.position = position(of: block)
                    }
                }
                lastSectionKey = ""
            }
            if store.blocks != lastBlocks {
                syncBlocks()
                lastBlocks = store.blocks
                lastSectionKey = ""   // 块变了，截面状态重刷
            }
            let key = sectionKey()
            if key != lastSectionKey {
                lastSectionKey = key
                applySection()
            }
            sceneView?.setNeedsDisplay()
        }

        /// 截面状态指纹：位置量化到 0.05，拖动中的重复更新被合并
        private func sectionKey() -> String {
            let quantized = (store.sectionPosition * 20).rounded() / 20
            return "\(store.sectionAxis.rawValue)|\(quantized)|\(store.sectionStyle.rawValue)|\(store.onlySectionLayer)"
        }

        private func worldX(_ x: Int) -> Float { Float(x) - Float(store.gridSize - 1) / 2 }
        private func worldZ(_ z: Int) -> Float { Float(z) - Float(store.gridSize - 1) / 2 }
        private func position(of block: CubeBlock) -> SCNVector3 {
            SCNVector3(worldX(block.x), Float(block.y) + 0.5, worldZ(block.z))
        }

        private func rebuildFloor() {
            guard let world = worldNode else { return }
            floorNode?.removeFromParentNode()
            let floor = SCNNode()
            floor.name = "floor"
            let n = store.gridSize
            for x in 0..<n {
                for z in 0..<n {
                    let node = SCNNode(geometry: SharedAssets.floorGeometries[(x + z) % 2])
                    node.name = "floor:\(x):\(z)"
                    node.position = SCNVector3(worldX(x), -0.04, worldZ(z))
                    floor.addChildNode(node)
                }
            }
            world.addChildNode(floor)
            floorNode = floor
        }

        /// 只增删变化的块节点；改色只换共享几何引用
        private func syncBlocks() {
            guard let world = worldNode else { return }
            let currentIDs = Set(store.blocks.map { $0.id })
            for (id, node) in cubeNodes where !currentIDs.contains(id) {
                node.removeFromParentNode()
                cubeNodes.removeValue(forKey: id)
            }
            for block in store.blocks {
                if let node = cubeNodes[block.id] {
                    node.position = position(of: block)
                } else {
                    let node = SCNNode(geometry: SharedAssets.normalGeometries[block.colorIndex % Palette.count])
                    node.name = "cube:\(block.id.uuidString)"
                    node.position = position(of: block)
                    world.addChildNode(node)
                    cubeNodes[block.id] = node
                }
            }
        }

        // MARK: 截面（轻量属性更新，不重建节点树）

        private enum SectionClass { case kept, cut, beyond, hiddenByLayer }

        private func classify(_ block: CubeBlock) -> SectionClass {
            let c: Int
            switch store.sectionAxis {
            case .none: return .kept
            case .x: c = block.x
            case .y: c = block.y
            case .z: c = block.z
            }
            let p = store.sectionPosition
            if store.onlySectionLayer {
                let layer = min(max(Int(p.rounded(.down)), 0), store.sectionLimit - 1)
                if c == layer {
                    return (Double(c) < p && p < Double(c + 1)) ? .cut : .kept
                }
                return .hiddenByLayer
            }
            if Double(c + 1) <= p { return .kept }
            if Double(c) >= p { return .beyond }
            return .cut
        }

        private func applySection() {
            for block in store.blocks {
                guard let node = cubeNodes[block.id] else { continue }
                let color = ((block.colorIndex % Palette.count) + Palette.count) % Palette.count
                switch classify(block) {
                case .kept:
                    node.isHidden = false
                    node.opacity = 1
                    node.geometry = SharedAssets.normalGeometries[color]
                    removeSectionDecorations(from: node)
                case .beyond:
                    if store.sectionStyle == .hide {
                        node.isHidden = true
                    } else {
                        node.isHidden = false
                        node.opacity = 1
                        node.geometry = SharedAssets.translucentGeometries[color]
                    }
                    removeSectionDecorations(from: node)
                case .hiddenByLayer:
                    node.isHidden = true
                    removeSectionDecorations(from: node)
                case .cut:
                    node.isHidden = false
                    node.opacity = 1
                    node.geometry = SharedAssets.cutGeometries[color]
                    ensureSectionDecorations(on: node, block: block)
                }
            }
            updateSectionPlane()
        }

        private func removeSectionDecorations(from node: SCNNode) {
            for child in node.childNodes where child.name == "section-wire" || child.name == "section-cap" {
                child.removeFromParentNode()
            }
        }

        private func ensureSectionDecorations(on node: SCNNode, block: CubeBlock) {
            if node.childNode(withName: "section-wire", recursively: false) == nil {
                let wire = SCNNode(geometry: SharedAssets.wireGeometry)
                wire.name = "section-wire"
                node.addChildNode(wire)
            }
            let cap: SCNNode
            if let existing = node.childNode(withName: "section-cap", recursively: false) {
                cap = existing
            } else {
                cap = SCNNode(geometry: SharedAssets.capGeometry)
                cap.name = "section-cap"
                node.addChildNode(cap)
            }
            // 贴片位置随截面移动（块中心为原点）
            let p = Float(store.sectionPosition)
            switch store.sectionAxis {
            case .x:
                cap.position = SCNVector3((p - Float(block.x)) - 0.5, 0, 0)
                cap.eulerAngles = SCNVector3(0, Float.pi / 2, 0)
            case .y:
                cap.position = SCNVector3(0, (p - Float(block.y)) - 0.5, 0)
                cap.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)
            case .z:
                cap.position = SCNVector3(0, 0, (p - Float(block.z)) - 0.5)
                cap.eulerAngles = SCNVector3(0, 0, 0)
            case .none:
                break
            }
        }

        private func updateSectionPlane() {
            guard let world = worldNode else { return }
            if store.sectionAxis == .none {
                sectionPlaneNode?.isHidden = true
                return
            }
            let n = Float(store.gridSize)
            let h = Float(max(store.currentMaxHeight, 4))
            let p = Float(store.sectionPosition)

            let node: SCNNode
            if let existing = sectionPlaneNode {
                node = existing
            } else {
                node = SCNNode()
                node.name = "section-plane"
                node.renderingOrder = 10
                world.addChildNode(node)
                sectionPlaneNode = node
            }
            node.isHidden = false

            // 几何尺寸随轴向/结构变化时才重建这一张平面（单节点，成本可忽略）
            let width: Float = store.sectionAxis == .y ? n : n
            let height: Float = store.sectionAxis == .y ? n : h
            if let plane = node.geometry as? SCNPlane,
               abs(Float(plane.width) - width) < 0.01, abs(Float(plane.height) - height) < 0.01 {
                // 复用
            } else {
                let plane = SCNPlane(width: CGFloat(width), height: CGFloat(height))
                let mat = SCNMaterial()
                mat.diffuse.contents = UIColor.cyan.withAlphaComponent(0.16)
                mat.isDoubleSided = true
                mat.lightingModel = .constant
                mat.writesToDepthBuffer = false
                plane.materials = [mat]
                node.geometry = plane
            }

            switch store.sectionAxis {
            case .x:
                node.position = SCNVector3(p - n / 2, h / 2, 0)
                node.eulerAngles = SCNVector3(0, Float.pi / 2, 0)
            case .y:
                node.position = SCNVector3(0, p, 0)
                node.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)
            case .z:
                node.position = SCNVector3(0, h / 2, p - n / 2)
                node.eulerAngles = SCNVector3(0, 0, 0)
            case .none:
                break
            }
        }
    }
}
