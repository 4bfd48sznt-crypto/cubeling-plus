import Foundation
import SwiftUI
import UIKit

// MARK: - 调色板

enum Palette {
    static let uiColors: [UIColor] = [
        UIColor(red: 0.90, green: 0.25, blue: 0.22, alpha: 1), // 红
        UIColor(red: 0.96, green: 0.55, blue: 0.15, alpha: 1), // 橙
        UIColor(red: 0.98, green: 0.80, blue: 0.15, alpha: 1), // 黄
        UIColor(red: 0.30, green: 0.75, blue: 0.35, alpha: 1), // 绿
        UIColor(red: 0.15, green: 0.75, blue: 0.75, alpha: 1), // 青
        UIColor(red: 0.20, green: 0.45, blue: 0.95, alpha: 1), // 蓝
        UIColor(red: 0.60, green: 0.35, blue: 0.90, alpha: 1), // 紫
        UIColor(red: 0.95, green: 0.45, blue: 0.70, alpha: 1), // 粉
        UIColor(red: 0.55, green: 0.38, blue: 0.25, alpha: 1), // 棕
        UIColor(red: 0.55, green: 0.58, blue: 0.62, alpha: 1)  // 灰
    ]
    static let names = ["红", "橙", "黄", "绿", "青", "蓝", "紫", "粉", "棕", "灰"]
    static var count: Int { uiColors.count }

    static func uiColor(_ index: Int) -> UIColor {
        uiColors[((index % count) + count) % count]
    }
    static func color(_ index: Int) -> Color {
        Color(uiColor: uiColor(index))
    }
    /// 截面填充色（橙红，与调色板明显区分）
    static let sectionFill = UIColor(red: 1.0, green: 0.32, blue: 0.05, alpha: 1)
    /// 截面选点标记色（品红）
    static let pickMarker = UIColor(red: 1.0, green: 0.15, blue: 0.65, alpha: 1)

    /// 找与给定 RGB（0~1）最接近的调色板颜色（拍照生成用）
    static func nearestIndex(r: Double, g: Double, b: Double) -> Int {
        var best = 0
        var bestDist = Double.greatestFiniteMagnitude
        for (i, c) in uiColors.enumerated() {
            var cr: CGFloat = 0, cg: CGFloat = 0, cb: CGFloat = 0, ca: CGFloat = 0
            c.getRed(&cr, green: &cg, blue: &cb, alpha: &ca)
            let d = pow(Double(cr) - r, 2) + pow(Double(cg) - g, 2) + pow(Double(cb) - b, 2)
            if d < bestDist { bestDist = d; best = i }
        }
        return best
    }
}

// MARK: - 数据模型

/// 单个方块：对象局部整数坐标（可为负，变换后仍保持整数格）
struct CubeBlock: Identifiable, Codable, Hashable {
    var id: UUID
    var x: Int
    var y: Int
    var z: Int
    var colorIndex: Int

    init(x: Int, y: Int, z: Int, colorIndex: Int) {
        self.id = UUID()
        self.x = x; self.y = y; self.z = z
        self.colorIndex = colorIndex
    }
    init(id: UUID, x: Int, y: Int, z: Int, colorIndex: Int) {
        self.id = id
        self.x = x; self.y = y; self.z = z
        self.colorIndex = colorIndex
    }
    /// 局部坐标系中的方块中心
    var localCenter: Vec3 { Vec3(Double(x) + 0.5, Double(y) + 0.5, Double(z) + 0.5) }
}

/// 一个多面体对象（立体拼合的基本单位）
struct PolyObject: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var colorIndex: Int
    var locked: Bool
    var blocks: [CubeBlock]
    /// 世界坐标平移量（单位：方块边长）
    var offset: Vec3
    /// 任意角度姿态（度，绕对象质心旋转）
    var euler: Vec3

    init(name: String, colorIndex: Int, blocks: [CubeBlock]) {
        self.id = UUID()
        self.name = name
        self.colorIndex = colorIndex
        self.locked = false
        self.blocks = blocks
        self.offset = .zero
        self.euler = .zero
    }

    /// 质心（局部坐标，方块中心平均）
    var centroid: Vec3 {
        guard !blocks.isEmpty else { return Vec3(0.5, 0.5, 0.5) }
        let sum = blocks.reduce(Vec3.zero) { $0 + $1.localCenter }
        return sum / Double(blocks.count)
    }
    var rotation: Mat3 { Mat3(eulerDegrees: euler) }
    func block(atX x: Int, y: Int, z: Int) -> CubeBlock? {
        blocks.first { $0.x == x && $0.y == y && $0.z == z }
    }
}

/// 编辑模式：默认「查看」只旋转/缩放/选对象，点按绝不改模型（防误触）
enum EditMode: String, CaseIterable, Identifiable {
    case view = "查看"
    case add = "添加"
    case erase = "删除"
    case paint = "上色"
    case sectionPick = "选截面点"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .view: return "eye.fill"
        case .add: return "plus.square.fill"
        case .erase: return "eraser.fill"
        case .paint: return "paintbrush.fill"
        case .sectionPick: return "scissors"
        }
    }
    var hint: String {
        switch self {
        case .view: return "单指旋转、双指缩放；点方块只选中它所属对象，不会改模型"
        case .add: return "点方块任意一面，在该面外侧加一块；点底板在选中对象上加块"
        case .erase: return "点方块删除它（锁定对象删不了）"
        case .paint: return "点方块改成当前颜色（锁定对象改不了）"
        case .sectionPick: return "依次点方块顶点/面心选点，吸附到半格网格"
        }
    }
}

/// 截面定义方式
enum SectionKind: String, CaseIterable, Identifiable {
    case off = "关"
    case threePoint = "三点定面"
    case twoPoint = "两点定面"
    case axis = "常规平面"
    var id: String { rawValue }
    var neededPoints: Int {
        switch self {
        case .threePoint: return 3
        case .twoPoint: return 2
        case .off, .axis: return 0
        }
    }
}

enum ViewTab: String, CaseIterable, Identifiable {
    case scene3D = "3D"
    case plan = "平面图"
    case ortho = "三视图"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .scene3D: return "cube.transparent"
        case .plan: return "square.grid.3x3.fill"
        case .ortho: return "rectangle.3.group.fill"
        }
    }
}

// MARK: - 持久化

private struct SavedStateV2: Codable {
    var objects: [PolyObject]
    var gridSize: Int
    var selectedObjectID: UUID?
}

/// v1 存档格式（仅用于迁移）
private struct SavedStateV1: Codable {
    struct Block: Codable {
        var id: UUID
        var x: Int
        var y: Int
        var z: Int
        var colorIndex: Int
    }
    var blocks: [Block]
    var gridSize: Int
}

// MARK: - 状态存储

final class StructureStore: ObservableObject {
    @Published private(set) var objects: [PolyObject] = []
    @Published var selectedObjectID: UUID?
    @Published var gridSize: Int = 10 {
        didSet {
            let clamped = min(12, max(4, gridSize))
            if clamped != gridSize { gridSize = clamped }
            if gridSize != oldValue { bumpAndSave() }
        }
    }
    @Published var mode: EditMode = .view {
        didSet { revision += 1 }
    }
    @Published var selectedColor: Int = 5 {
        didSet { revision += 1 }
    }
    @Published var autoColorByLayer: Bool = false

    // 截面状态
    @Published var sectionKind: SectionKind = .off {
        didSet { revision += 1 }
    }
    @Published private(set) var pickedPoints: [Vec3] = []
    /// 截面平行移动量（沿法向，单位：方块边长）
    @Published var sectionOffset: Double = 0 {
        didSet { revision += 1 }
    }
    /// 两点定面：平面绕两点连线转过的角度（度）
    @Published var sectionAngle: Double = 0 {
        didSet { revision += 1 }
    }
    @Published var axisChoice: Int = 0 { // 0=X 1=Y 2=Z
        didSet { revision += 1 }
    }
    @Published var axisPosition: Double = 5 {
        didSet { revision += 1 }
    }
    @Published var flipSide: Bool = false {
        didSet { revision += 1 }
    }
    @Published var showSectionPlane: Bool = true {
        didSet { revision += 1 }
    }

    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    /// 轻提示（锁定拦截、选点进度等），UI 显示后自动消失
    @Published var toast: String = ""
    /// 每次可见状态变化 +1，SceneKit 层据此增量同步
    @Published private(set) var revision: Int = 0

    /// 下一次 SceneKit 同步的补间时长（秒）；0 = 直接跟手（滑杆类连续变化）
    private(set) var pendingAnimation: Double = 0
    func markAnimated(_ duration: Double) {
        pendingAnimation = max(pendingAnimation, duration)
    }
    func consumeAnimationDuration() -> Double {
        defer { pendingAnimation = 0 }
        return pendingAnimation
    }

    private struct Snapshot {
        var objects: [PolyObject]
        var selectedObjectID: UUID?
    }
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    let maxBlocksTotal = 2000

    init() {
        load()
        if objects.isEmpty {
            objects = [Self.exampleObject(gridSize: gridSize)]
            selectedObjectID = objects.first?.id
        }
        if selectedObjectID == nil || !objects.contains(where: { $0.id == selectedObjectID }) {
            selectedObjectID = objects.first?.id
        }
    }

    // MARK: 查询

    var totalBlocks: Int { objects.reduce(0) { $0 + $1.blocks.count } }
    var selectedObject: PolyObject? { objects.first { $0.id == selectedObjectID } }

    func object(id: UUID) -> PolyObject? { objects.first { $0.id == id } }

    /// 局部坐标 -> 世界坐标（未旋转时）：底板居中，y 为高度
    func worldFromLocal(_ p: Vec3) -> Vec3 {
        Vec3(p.x - Double(gridSize) / 2, p.y, p.z - Double(gridSize) / 2)
    }
    /// 对象节点在世界中的位置（质心处）
    func objectNodePosition(_ object: PolyObject) -> Vec3 {
        worldFromLocal(object.centroid) + object.offset
    }
    /// 某方块中心的世界坐标（计入对象旋转/平移）
    func worldCenter(object: PolyObject, block: CubeBlock) -> Vec3 {
        objectNodePosition(object) + object.rotation.apply(block.localCenter - object.centroid)
    }
    /// 批量世界中心：质心/旋转只算一次（滑杆拖动时逐块重算是掉帧主因）
    func worldCenters(object: PolyObject) -> [Vec3] {
        let centroid = object.centroid
        let rotation = object.rotation
        let origin = objectNodePosition(object)
        return object.blocks.map { origin + rotation.apply($0.localCenter - centroid) }
    }

    /// 当前截面平面（无截面或选点未完成/三点共线时为 nil）
    var currentPlane: Plane? {
        let plane: Plane?
        switch sectionKind {
        case .off:
            plane = nil
        case .axis:
            let n: Vec3
            let point: Vec3
            switch axisChoice {
            case 0:
                n = .unitX
                point = Vec3(axisPosition - Double(gridSize) / 2, 0, 0)
            case 1:
                n = .unitY
                point = Vec3(0, axisPosition, 0)
            default:
                n = .unitZ
                point = Vec3(0, 0, axisPosition - Double(gridSize) / 2)
            }
            plane = Plane(normal: n, point: point + n * sectionOffset)
        case .threePoint:
            guard pickedPoints.count >= 3 else { return nil }
            let a = pickedPoints[0], b = pickedPoints[1], c = pickedPoints[2]
            let n = (b - a).cross(c - a)
            guard n.length > 1e-6 else { return nil }
            let unit = n.normalized
            plane = Plane(normal: unit, point: a + unit * sectionOffset)
        case .twoPoint:
            guard pickedPoints.count >= 2 else { return nil }
            let a = pickedPoints[0], b = pickedPoints[1]
            let u = (b - a).normalized
            guard u.length > 0.5 else { return nil }
            // 初始法向：与连线垂直的稳定方向，再绕连线转 sectionAngle
            let ref = abs(u.y) < 0.9 ? Vec3.unitY : Vec3.unitX
            let n0 = u.cross(ref).normalized
            let n = n0.rotated(around: u, angle: sectionAngle * Double.pi / 180)
            let mid = (a + b) / 2
            plane = Plane(normal: n, point: mid + n * sectionOffset)
        }
        guard let p = plane else { return nil }
        return flipSide ? p.flipped : p
    }

    /// 三点是否共线（选满 3 点但定不出平面）
    var threePointsCollinear: Bool {
        guard sectionKind == .threePoint, pickedPoints.count >= 3 else { return false }
        let a = pickedPoints[0], b = pickedPoints[1], c = pickedPoints[2]
        return (b - a).cross(c - a).length <= 1e-6
    }

    private var overlapCacheKey: String = ""
    private var overlapCacheValue: Int = 0

    /// 对象间重叠的方块对数（估算：世界中心距 < 0.85 视为重叠），带指纹缓存
    var overlapPairCount: Int {
        var fingerprint = ""
        for object in objects {
            var sum = 0
            for block in object.blocks { sum += block.x * 3 + block.y * 5 + block.z * 7 }
            fingerprint += "\(object.id.uuidString)|\(object.blocks.count)|\(sum)|\(object.offset)|\(object.euler);"
        }
        if fingerprint == overlapCacheKey { return overlapCacheValue }
        var centers: [(objectID: UUID, center: Vec3)] = []
        for object in objects {
            for center in worldCenters(object: object) {
                centers.append((object.id, center))
            }
        }
        // 空间哈希：按 1.0 网格分桶，只查相邻桶
        var buckets: [String: [Int]] = [:]
        func key(_ c: Vec3) -> String {
            "\(Int(floor(c.x))),\(Int(floor(c.y))),\(Int(floor(c.z)))"
        }
        for (i, item) in centers.enumerated() {
            buckets[key(item.center), default: []].append(i)
        }
        var count = 0
        for (i, item) in centers.enumerated() {
            let bx = Int(floor(item.center.x)), by = Int(floor(item.center.y)), bz = Int(floor(item.center.z))
            for dx in -1...1 {
                for dy in -1...1 {
                    for dz in -1...1 {
                        for j in buckets["\(bx + dx),\(by + dy),\(bz + dz)"] ?? [] where j > i {
                            let other = centers[j]
                            if other.objectID != item.objectID,
                               (other.center - item.center).length < 0.85 {
                                count += 1
                            }
                        }
                    }
                }
            }
        }
        overlapCacheKey = fingerprint
        overlapCacheValue = count
        return count
    }

    // MARK: 撤销/保存基础设施

    private func pushUndo() {
        undoStack.append(Snapshot(objects: objects, selectedObjectID: selectedObjectID))
        if undoStack.count > 80 { undoStack.removeFirst() }
        redoStack.removeAll()
        refreshUndoFlags()
    }
    private func refreshUndoFlags() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }
    private func bumpAndSave() {
        revision += 1
        save()
    }
    func undo() {
        markAnimated(0.3)
        guard let snap = undoStack.popLast() else { return }
        redoStack.append(Snapshot(objects: objects, selectedObjectID: selectedObjectID))
        objects = snap.objects
        selectedObjectID = snap.selectedObjectID
        refreshUndoFlags()
        bumpAndSave()
    }
    func redo() {
        markAnimated(0.3)
        guard let snap = redoStack.popLast() else { return }
        undoStack.append(Snapshot(objects: objects, selectedObjectID: selectedObjectID))
        objects = snap.objects
        selectedObjectID = snap.selectedObjectID
        refreshUndoFlags()
        bumpAndSave()
    }

    // MARK: 对象管理

    private func nextObjectName() -> String {
        "对象\(objects.count + 1)"
    }

    /// 新建对象（中央一块起步），并选中它
    func addObject() {
        pushUndo()
        let c = gridSize / 2
        let object = PolyObject(name: nextObjectName(),
                                colorIndex: objects.count % Palette.count,
                                blocks: [CubeBlock(x: c, y: 0, z: c, colorIndex: selectedColor)])
        objects.append(object)
        selectedObjectID = object.id
        markAnimated(0.3)
        bumpAndSave()
        toast = "已新建\(object.name)，切到「添加」模式搭它"
    }

    /// 以现成方块集合载入新对象（图形库/拍照生成），坐标自动平移到到板中央
    func addObject(name: String, blocks: [CubeBlock], centerOnBoard: Bool = true) {
        guard !blocks.isEmpty else { return }
        pushUndo()
        var shifted = blocks
        if centerOnBoard {
            let minX = blocks.map { $0.x }.min() ?? 0
            let maxX = blocks.map { $0.x }.max() ?? 0
            let minZ = blocks.map { $0.z }.min() ?? 0
            let maxZ = blocks.map { $0.z }.max() ?? 0
            let minY = blocks.map { $0.y }.min() ?? 0
            let dx = gridSize / 2 - (minX + maxX) / 2
            let dz = gridSize / 2 - (minZ + maxZ) / 2
            shifted = blocks.map {
                CubeBlock(x: $0.x + dx, y: $0.y - minY, z: $0.z + dz, colorIndex: $0.colorIndex)
            }
        }
        let object = PolyObject(name: name,
                                colorIndex: shifted.first?.colorIndex ?? selectedColor,
                                blocks: shifted)
        objects.append(object)
        selectedObjectID = object.id
        markAnimated(0.3)
        bumpAndSave()
        toast = "已载入「\(name)」（\(shifted.count) 块）"
    }

    func deleteObject(id: UUID) {
        guard objects.contains(where: { $0.id == id }) else { return }
        pushUndo()
        objects.removeAll { $0.id == id }
        if selectedObjectID == id {
            selectedObjectID = objects.first?.id
        }
        markAnimated(0.3)
        bumpAndSave()
    }

    func duplicateObject(id: UUID) {
        guard let source = object(id: id) else { return }
        pushUndo()
        var copy = source
        copy.id = UUID()
        copy.name = source.name + " 副本"
        copy.locked = false
        copy.blocks = source.blocks.map {
            CubeBlock(x: $0.x, y: $0.y, z: $0.z, colorIndex: $0.colorIndex)
        }
        copy.offset = source.offset + Vec3(2, 0, 0)
        objects.append(copy)
        selectedObjectID = copy.id
        markAnimated(0.3)
        bumpAndSave()
    }

    func selectObject(id: UUID) {
        guard selectedObjectID != id else { return }
        selectedObjectID = id
        revision += 1
    }

    func setLocked(id: UUID, locked: Bool) {
        guard let idx = objects.firstIndex(where: { $0.id == id }) else { return }
        objects[idx].locked = locked
        bumpAndSave()
        toast = locked ? "已锁定：不能增删/上色，可旋转翻转平移拼合" : "已解锁"
    }

    func renameObject(id: UUID, name: String) {
        guard let idx = objects.firstIndex(where: { $0.id == id }),
              !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        objects[idx].name = name
        bumpAndSave()
    }

    /// 整对象换色（所有方块）
    func paintWholeObject(id: UUID) {
        guard let idx = objects.firstIndex(where: { $0.id == id }) else { return }
        if objects[idx].locked {
            toast = "对象已锁定，先解锁再上色"
            return
        }
        pushUndo()
        objects[idx].colorIndex = selectedColor
        for i in objects[idx].blocks.indices {
            objects[idx].blocks[i].colorIndex = selectedColor
        }
        bumpAndSave()
    }

    // MARK: 方块编辑（锁定拦截）

    private func editableIndex(of objectID: UUID) -> Int? {
        guard let idx = objects.firstIndex(where: { $0.id == objectID }) else { return nil }
        if objects[idx].locked {
            toast = "「\(objects[idx].name)」已锁定，不能增删/上色"
            return nil
        }
        return idx
    }

    /// 在对象局部坐标加一块（占用/超限则忽略）
    func addBlock(objectID: UUID, x: Int, y: Int, z: Int) {
        guard totalBlocks < maxBlocksTotal else {
            toast = "方块总数已达上限 \(maxBlocksTotal)"
            return
        }
        guard let idx = editableIndex(of: objectID) else { return }
        guard objects[idx].block(atX: x, y: y, z: z) == nil else { return }
        pushUndo()
        let color = autoColorByLayer ? ((y % Palette.count) + Palette.count) % Palette.count : selectedColor
        objects[idx].blocks.append(CubeBlock(x: x, y: y, z: z, colorIndex: color))
        markAnimated(0.18)
        bumpAndSave()
    }

    /// 点底板：在选中对象对应列向上叠（该列已有块则叠到顶）
    func addBlockOnFloor(cellX: Int, cellZ: Int) {
        guard let object = selectedObject else {
            toast = "先新建或选中一个对象"
            return
        }
        // 计入对象平移的整数部分，使落点大致在点击处
        let localX = cellX - Int(object.offset.x.rounded())
        let localZ = cellZ - Int(object.offset.z.rounded())
        let topY = object.blocks.filter { $0.x == localX && $0.z == localZ }.map { $0.y }.max() ?? -1
        addBlock(objectID: object.id, x: localX, y: topY + 1, z: localZ)
    }

    func removeBlock(objectID: UUID, blockID: UUID) {
        guard let idx = editableIndex(of: objectID) else { return }
        guard objects[idx].blocks.contains(where: { $0.id == blockID }) else { return }
        pushUndo()
        objects[idx].blocks.removeAll { $0.id == blockID }
        markAnimated(0.18)
        bumpAndSave()
    }

    func paintBlock(objectID: UUID, blockID: UUID) {
        guard let idx = editableIndex(of: objectID) else { return }
        guard let bi = objects[idx].blocks.firstIndex(where: { $0.id == blockID }),
              objects[idx].blocks[bi].colorIndex != selectedColor else { return }
        pushUndo()
        objects[idx].blocks[bi].colorIndex = selectedColor
        bumpAndSave()
    }

    func clearAll() {
        guard !objects.isEmpty else { return }
        pushUndo()
        objects = []
        selectedObjectID = nil
        markAnimated(0.3)
        bumpAndSave()
    }

    func loadExample() {
        pushUndo()
        let object = Self.exampleObject(gridSize: gridSize)
        objects.append(object)
        selectedObjectID = object.id
        markAnimated(0.3)
        bumpAndSave()
    }

    static func exampleObject(gridSize: Int) -> PolyObject {
        var blocks: [CubeBlock] = []
        let cx = gridSize / 2, cz = gridSize / 2
        for x in (cx - 2)...(cx + 2) {
            for z in (cz - 2)...(cz + 2) {
                blocks.append(CubeBlock(x: x, y: 0, z: z, colorIndex: 5))
            }
        }
        for x in (cx - 1)...(cx + 1) {
            for z in (cz - 1)...(cz + 1) {
                blocks.append(CubeBlock(x: x, y: 1, z: z, colorIndex: 4))
            }
        }
        for (dx, dz) in [(0, 0), (1, 0), (-1, 0), (0, 1), (0, -1)] {
            blocks.append(CubeBlock(x: cx + dx, y: 2, z: cz + dz, colorIndex: 3))
        }
        blocks.append(CubeBlock(x: cx, y: 3, z: cz, colorIndex: 0))
        blocks.append(CubeBlock(x: cx, y: 4, z: cz, colorIndex: 2))
        return PolyObject(name: "示例塔", colorIndex: 5, blocks: blocks)
    }

    // MARK: 对象变换（锁定状态下同样允许，用于拼合）

    /// 绕轴 90° 旋转（改方块整数坐标；先绕原点精确旋转保持整数格，
    /// 再整数平移使包围盒中心回到原位附近，位置不跳）
    func rotate90(objectID: UUID, axis: Int) {
        guard let idx = objects.firstIndex(where: { $0.id == objectID }),
              !objects[idx].blocks.isEmpty else { return }
        pushUndo()
        let blocks = objects[idx].blocks
        func center(_ values: [Int]) -> Double {
            Double((values.min() ?? 0) + (values.max() ?? 0)) / 2
        }
        let oldCenter = Vec3(center(blocks.map { $0.x }),
                             center(blocks.map { $0.y }),
                             center(blocks.map { $0.z }))
        var rotated = blocks.map { b -> CubeBlock in
            switch axis {
            case 0: return CubeBlock(id: b.id, x: b.x, y: b.z, z: -b.y, colorIndex: b.colorIndex)
            case 1: return CubeBlock(id: b.id, x: b.z, y: b.y, z: -b.x, colorIndex: b.colorIndex)
            default: return CubeBlock(id: b.id, x: b.y, y: -b.x, z: b.z, colorIndex: b.colorIndex)
            }
        }
        let newCenter = Vec3(center(rotated.map { $0.x }),
                             center(rotated.map { $0.y }),
                             center(rotated.map { $0.z }))
        let dx = Int((oldCenter.x - newCenter.x).rounded())
        let dy = Int((oldCenter.y - newCenter.y).rounded())
        let dz = Int((oldCenter.z - newCenter.z).rounded())
        rotated = rotated.map {
            CubeBlock(id: $0.id, x: $0.x + dx, y: $0.y + dy, z: $0.z + dz, colorIndex: $0.colorIndex)
        }
        objects[idx].blocks = rotated
        markAnimated(0.35)
        bumpAndSave()
    }

    /// 镜像翻转（axis: 0=左右 1=上下 2=前后）
    func flip(objectID: UUID, axis: Int) {
        guard let idx = objects.firstIndex(where: { $0.id == objectID }),
              !objects[idx].blocks.isEmpty else { return }
        pushUndo()
        let blocks = objects[idx].blocks
        let xs = blocks.map { $0.x }, ys = blocks.map { $0.y }, zs = blocks.map { $0.z }
        let sumX = (xs.min() ?? 0) + (xs.max() ?? 0)
        let sumY = (ys.min() ?? 0) + (ys.max() ?? 0)
        let sumZ = (zs.min() ?? 0) + (zs.max() ?? 0)
        objects[idx].blocks = blocks.map { b in
            switch axis {
            case 0: return CubeBlock(id: b.id, x: sumX - b.x, y: b.y, z: b.z, colorIndex: b.colorIndex)
            case 1: return CubeBlock(id: b.id, x: b.x, y: sumY - b.y, z: b.z, colorIndex: b.colorIndex)
            default: return CubeBlock(id: b.id, x: b.x, y: b.y, z: sumZ - b.z, colorIndex: b.colorIndex)
            }
        }
        markAnimated(0.35)
        bumpAndSave()
    }

    func translate(objectID: UUID, delta: Vec3) {
        guard let idx = objects.firstIndex(where: { $0.id == objectID }) else { return }
        objects[idx].offset = objects[idx].offset + delta
        markAnimated(0.3)
        bumpAndSave()
    }

    private var pendingSaveWork: DispatchWorkItem?

    func setEuler(objectID: UUID, euler: Vec3) {
        guard let idx = objects.firstIndex(where: { $0.id == objectID }) else { return }
        objects[idx].euler = euler
        revision += 1
        // 滑杆连续变化：防抖保存，避免每 tick 写盘掉帧
        pendingSaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.save() }
        pendingSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func resetTransform(objectID: UUID) {
        guard let idx = objects.firstIndex(where: { $0.id == objectID }) else { return }
        pushUndo()
        objects[idx].offset = .zero
        objects[idx].euler = .zero
        markAnimated(0.35)
        bumpAndSave()
    }

    // MARK: 截面选点

    /// 开始选点（切到选点模式，清空已选）
    func beginSectionPicking(kind: SectionKind) {
        sectionKind = kind
        pickedPoints = []
        sectionOffset = 0
        sectionAngle = 0
        flipSide = false
        mode = .sectionPick
        toast = kind == .threePoint ? "依次点 3 个顶点/面心定截面" : "依次点 2 个点定截面"
        revision += 1
    }

    func clearSection() {
        sectionKind = .off
        pickedPoints = []
        sectionOffset = 0
        sectionAngle = 0
        flipSide = false
        if mode == .sectionPick { mode = .view }
        revision += 1
    }

    func undoLastPick() {
        guard !pickedPoints.isEmpty else { return }
        pickedPoints.removeLast()
        mode = .sectionPick
        revision += 1
    }

    /// 吸附到半格网格后加入选点（重复点忽略）；选满自动切回查看模式
    func addPickedPoint(_ worldPoint: Vec3) {
        let needed = sectionKind.neededPoints
        guard needed > 0, pickedPoints.count < needed else { return }
        let snapped = Vec3((worldPoint.x * 2).rounded() / 2,
                           (worldPoint.y * 2).rounded() / 2,
                           (worldPoint.z * 2).rounded() / 2)
        if pickedPoints.contains(where: { ($0 - snapped).length < 0.01 }) {
            toast = "这个点已经选过了，换一个位置"
            return
        }
        pickedPoints.append(snapped)
        if pickedPoints.count >= needed {
            if threePointsCollinear {
                toast = "三点共线定不出平面，撤销一点重选"
                mode = .sectionPick
            } else {
                mode = .view
                toast = "截面已生成，可拖滑杆平行移动/翻转保留侧"
            }
        } else {
            toast = "已选 \(pickedPoints.count)/\(needed) 点"
        }
        revision += 1
    }

    // MARK: 持久化（v2 格式；读到 v1 自动迁移；损坏则安全重置不崩溃）

    private var saveURL: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return dir.appendingPathComponent("structure-v2.json")
    }
    private var legacyURL: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return dir.appendingPathComponent("structure.json")
    }

    private func save() {
        let state = SavedStateV2(objects: objects, gridSize: gridSize, selectedObjectID: selectedObjectID)
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: saveURL, options: .atomic)
        }
    }

    private func load() {
        if let data = try? Data(contentsOf: saveURL),
           let state = try? JSONDecoder().decode(SavedStateV2.self, from: data) {
            objects = state.objects
            gridSize = min(12, max(4, state.gridSize))
            selectedObjectID = state.selectedObjectID
            return
        }
        // v1 迁移：全部方块变成一个对象
        if let data = try? Data(contentsOf: legacyURL),
           let legacy = try? JSONDecoder().decode(SavedStateV1.self, from: data),
           !legacy.blocks.isEmpty {
            let blocks = legacy.blocks.map {
                CubeBlock(x: $0.x, y: $0.y, z: $0.z, colorIndex: $0.colorIndex)
            }
            let object = PolyObject(name: "我的结构", colorIndex: 5, blocks: blocks)
            objects = [object]
            selectedObjectID = object.id
            gridSize = min(12, max(4, legacy.gridSize))
            save()
        }
    }
}
