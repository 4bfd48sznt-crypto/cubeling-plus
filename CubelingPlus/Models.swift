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
    /// 曲面体参数（圆柱/球/圆台/圆环/空心管道）；nil 为方块对象。
    /// 可选字段，旧存档无此键可正常解码（安全兼容）。
    var curved: CurvedSpec?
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
        self.curved = nil
        self.offset = .zero
        self.euler = .zero
    }

    /// 质心（局部坐标，方块中心平均）
    var isCurved: Bool { curved != nil }
    /// 空对象：新建后尚未放第一块（非曲面体且无方块）
    var isEmpty: Bool { curved == nil && blocks.isEmpty }
    var centroid: Vec3 {
        if let curved {
            // 曲面体锚点：底板中央上方，几何中心落在锚点处
            return Vec3(5, curved.anchorHeight, 5)
        }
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

/// 对象位姿（拼合动画的起点/终点）
struct ObjectPose: Codable, Equatable {
    var offset: Vec3
    var euler: Vec3
}

/// 相机位姿（题卡保存/恢复视角用）
struct CameraPose: Codable, Equatable {
    var position: Vec3
    var qw: Double
    var qx: Double
    var qy: Double
    var qz: Double
}

/// 截面状态快照（题卡保存/恢复用）
struct SectionState: Codable, Equatable {
    var kindRaw: String
    var pickedPoints: [Vec3]
    var pickedPointOwners: [UUID?]
    var offset: Double
    var angle: Double
    var axisChoice: Int
    var axisPosition: Double
    var flipSide: Bool
    var showPlane: Bool
    /// v6：三点拖动旋转角与被拖点序号（可选，旧题卡无此键可正常解码）
    var rotation: Double?
    var dragIndex: Int?
}

/// 题卡：当前立体（多对象+曲面体）+ 截面 + 相机视角 + 名称/来源备注
struct SavedCard: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var note: String
    var createdAt: Date
    var objects: [PolyObject]
    var gridSize: Int
    var selectedObjectID: UUID?
    var section: SectionState
    var camera: CameraPose?

    var objectCount: Int { objects.count }
    var blockCount: Int { objects.reduce(0) { $0 + $1.blocks.count } }
    var hasSection: Bool { section.kindRaw != SectionKind.off.rawValue }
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
    /// 每个截面选点所属对象（点在底板上为 nil），与 pickedPoints 一一对应；
    /// 删除对象/清空/撤销时据此同步清理，杜绝无物体却残留截面点
    @Published private(set) var pickedPointOwners: [UUID?] = []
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
    /// v6 三点定面单点拖动旋转：绕另两点连线转过的角度（度），
    /// 与控制台旋转滑杆双向同步；被拖点序号 sectionDragIndex（默认第 3 点）
    @Published var sectionRotation: Double = 0 {
        didSet { revision += 1 }
    }
    @Published private(set) var sectionDragIndex: Int = 2
    /// 拖动手柄/箭头时的顶部读数（角度/平移距离），空字符串不显示；
    /// 只在取整值变化时更新，避免拖动中高频刷新 SwiftUI
    @Published var sectionDragReadout: String = ""
    /// 手柄唤醒信号（截面建立/拖滑杆/松手时 +1，SceneKit 层据此放大手柄并重置收起计时）
    @Published private(set) var handleWakeRequest: Int = 0
    func wakeSectionHandles() { handleWakeRequest += 1 }
    @Published var showSectionPlane: Bool = true {
        didSet { revision += 1 }
    }

    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    /// 轻提示（锁定拦截、选点进度等），UI 显示后自动消失
    @Published var toast: String = ""
    /// 每次可见状态变化 +1，SceneKit 层据此增量同步
    @Published private(set) var revision: Int = 0

    // MARK: 拼合动画状态
    /// 演示中（编辑禁用，相机可转）；进度 0=分散起点，1=拼合完成
    @Published private(set) var assemblyActive = false
    @Published var assemblyPlaying = false
    @Published var assemblyProgress: Double = 0
    /// 播放速度倍率（0.25~2.5）
    @Published var assemblySpeed: Double = 1.0
    /// 每次开始演示 +1，SceneKit 层据此识别新会话
    @Published private(set) var assemblySession: Int = 0
    private(set) var assemblyStartPoses: [UUID: ObjectPose] = [:]
    private(set) var assemblyEndPoses: [UUID: ObjectPose] = [:]
    private(set) var assemblyOrder: [UUID] = []
    /// 用户手动保存的分散起点（可选；无则自动散开）
    @Published private(set) var capturedStartPoses: [UUID: ObjectPose] = [:]

    // MARK: 自动拼合求解状态（v9，后台搜索、界面只显示简洁等待）
    @Published private(set) var solverRunning = false
    @Published var solverAllowMirror = false
    /// 最近一次求解结果说明（尺寸/空缺/是否正方体），空为无
    @Published private(set) var solverResultText = ""
    private var solverToken: SolverCancelToken?
    private var solverGeneration = 0
    var hasCapturedStart: Bool { !capturedStartPoses.isEmpty }
    /// 1 倍速下整段时长（秒）：v7 逐个顺序拼合，总时长随对象数分配
    /// （每件约 1.7 秒含落位停顿，上限约 9 秒防拖沓；单对象不变）
    var assemblyDuration: Double {
        let count = assemblyOrder.count
        if count <= 1 { return 3.2 }
        return min(9.0, max(3.2, Double(count) * 1.7))
    }
    /// 每件占其时间槽的飞行比例，其余为落位停顿（下一个才出发）
    static let assemblyFlightFraction: Double = 0.85
    /// 进度 p 时已落位的对象数（SceneKit 层落位震动用）
    func assemblyLandedCount(progress: Double) -> Int {
        let count = assemblyOrder.count
        guard count > 1 else { return progress >= 1 ? count : 0 }
        return (0..<count).filter {
            progress * Double(count) >= Double($0) + Self.assemblyFlightFraction
        }.count
    }

    // MARK: 题卡
    @Published private(set) var cards: [SavedCard] = []
    /// 相机捕获请求计数（保存题卡时 SceneKit 层回填当前相机位姿）
    @Published private(set) var cameraCaptureRequest: Int = 0
    /// 相机恢复请求计数 + 目标位姿（打开题卡时）
    @Published private(set) var cameraRestoreRequest: Int = 0
    private(set) var cameraRestorePose: CameraPose?
    private var pendingCardName: String?
    private var pendingCardNote: String = ""

    /// 滑杆连续拖动中（截面/姿态/尺寸）：SceneKit 层据此粗采样+节流同步，
    /// 松手后精细重算一次。拖动中不写盘（保存已防抖）。
    private(set) var continuousDragActive = false
    func beginContinuousDrag() { continuousDragActive = true }
    func endContinuousDrag() {
        continuousDragActive = false
        revision += 1 // 松手精细化重算截面填充
    }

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
        // 截面状态一并入快照，撤销/重做后截面与物体严格一致
        var sectionKind: SectionKind
        var pickedPoints: [Vec3]
        var pickedPointOwners: [UUID?]
        var sectionOffset: Double
        var sectionAngle: Double
        var axisChoice: Int
        var axisPosition: Double
        var flipSide: Bool
        var sectionRotation: Double
        var sectionDragIndex: Int
    }
    private func makeSnapshot() -> Snapshot {
        Snapshot(objects: objects, selectedObjectID: selectedObjectID,
                 sectionKind: sectionKind, pickedPoints: pickedPoints,
                 pickedPointOwners: pickedPointOwners,
                 sectionOffset: sectionOffset, sectionAngle: sectionAngle,
                 axisChoice: axisChoice, axisPosition: axisPosition,
                 flipSide: flipSide, sectionRotation: sectionRotation,
                 sectionDragIndex: sectionDragIndex)
    }
    private func restoreSnapshot(_ snap: Snapshot) {
        objects = snap.objects
        selectedObjectID = snap.selectedObjectID
        sectionKind = snap.sectionKind
        pickedPoints = snap.pickedPoints
        pickedPointOwners = snap.pickedPointOwners
        sectionOffset = snap.sectionOffset
        sectionAngle = snap.sectionAngle
        axisChoice = snap.axisChoice
        axisPosition = snap.axisPosition
        flipSide = snap.flipSide
        sectionRotation = snap.sectionRotation
        sectionDragIndex = snap.sectionDragIndex
        validateSectionConsistency()
    }
    /// 截面一致性校验（删除/清空/撤销/重做后调用）：
    /// 无对象、或选点所属对象已不存在时，截面选点/平面/填充整体重置，
    /// 不留孤立标记。返回是否发生了重置。
    @discardableResult
    func validateSectionConsistency() -> Bool {
        let hasSolid = objects.contains { $0.isCurved || !$0.blocks.isEmpty }
        let ownerGone = pickedPointOwners.contains { owner in
            guard let owner else { return false }
            // 所属对象已删除，或已被删空（无方块且非曲面体），都算依附消失
            guard let object = objects.first(where: { $0.id == owner }) else { return true }
            return !object.isCurved && object.blocks.isEmpty
        }
        guard !hasSolid || ownerGone else { return false }
        if sectionKind == .off && pickedPoints.isEmpty { return false }
        resetSectionState()
        return true
    }
    private func resetSectionState() {
        sectionKind = .off
        pickedPoints = []
        pickedPointOwners = []
        sectionOffset = 0
        sectionAngle = 0
        sectionRotation = 0
        sectionDragReadout = ""
        flipSide = false
        if mode == .sectionPick { mode = .view }
    }
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    let maxBlocksTotal = 2000

    init() {
        load()
        // v9.2：题卡延后到首帧后加载，启动路径只读当前存档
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
    /// 是否有实体对象（非空方块对象或曲面体）
    var hasSolidObject: Bool { objects.contains { $0.isCurved || !$0.blocks.isEmpty } }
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
            var unit = n.normalized
            var anchor = a
            if sectionRotation != 0 {
                // 单点拖动旋转：绕另两点连线（转轴）旋转法线，
                // 平面锚点取转轴上一点，保证平面始终过转轴
                let others = sectionAxisPoints
                let axis = (others.1 - others.0).normalized
                if axis.length > 0.5 {
                    unit = unit.rotated(around: axis,
                                        angle: sectionRotation * Double.pi / 180).normalized
                    anchor = others.0
                }
            }
            plane = Plane(normal: unit, point: anchor + unit * sectionOffset)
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

    /// 三点定面转轴两端点（被拖点之外的两点）
    var sectionAxisPoints: (Vec3, Vec3) {
        let others = pickedPoints.enumerated()
            .filter { $0.offset != sectionDragIndex }.map { $0.element }
        guard others.count >= 2 else { return (.zero, .unitX) }
        return (others[0], others[1])
    }

    /// 手柄显示位置：被拖点随旋转角绕转轴移动，其余点原位。
    /// 选点未满时即已选点原位。
    var sectionHandlePoints: [Vec3] {
        guard sectionKind == .threePoint, pickedPoints.count >= 3,
              sectionRotation != 0 else { return pickedPoints }
        let (a, b) = sectionAxisPoints
        let axis = (b - a).normalized
        guard axis.length > 0.5, sectionDragIndex < pickedPoints.count else {
            return pickedPoints
        }
        var points = pickedPoints
        let p = points[sectionDragIndex]
        let proj = a + axis * (p - a).dot(axis)
        points[sectionDragIndex] = proj + (p - proj).rotated(
            around: axis, angle: sectionRotation * Double.pi / 180)
        return points
    }

    /// 把当前旋转角烘焙进被拖点坐标并清零（换拖另一个点/重新选点前调用），
    /// 保证截面平面不变、后续旋转以新姿态为基准
    func bakeSectionRotation() {
        guard sectionKind == .threePoint, pickedPoints.count >= 3,
              sectionRotation != 0 else { sectionRotation = 0; return }
        pickedPoints = sectionHandlePoints
        sectionRotation = 0
    }

    /// 切换被拖点（先烘焙旧旋转，平面不跳变）
    func setSectionDragIndex(_ index: Int) {
        guard index >= 0, index < 3, index != sectionDragIndex else { return }
        bakeSectionRotation()
        sectionDragIndex = index
        revision += 1
    }

    private var overlapCacheKey: Int = 0
    private var overlapCacheValue: Int = 0
    private var overlapCacheValid = false

    /// 对象间重叠的方块对数（估算：世界中心距 < 0.85 视为重叠），带指纹缓存
    var overlapPairCount: Int {
        // 滑杆连续拖动中直接用上次结果：姿态每 tick 变化会让指纹失效，
        // 全量重算（哈希全部方块+分桶）是拖动掉帧来源之一；松手后重绘自然刷新
        if continuousDragActive && overlapCacheValid { return overlapCacheValue }
        // 整数哈希指纹（避免每次 SwiftUI 重绘拼大字符串，滑杆拖动时尤甚）
        var hasher = Hasher()
        for object in objects {
            hasher.combine(object.id)
            hasher.combine(object.blocks.count)
            for block in object.blocks {
                hasher.combine(block.x); hasher.combine(block.y); hasher.combine(block.z)
            }
            hasher.combine(object.offset); hasher.combine(object.euler)
            hasher.combine(object.curved?.kind.rawValue)
            hasher.combine(object.curved?.radius)
            hasher.combine(object.curved?.secondaryRadius)
            hasher.combine(object.curved?.height)
        }
        let fingerprint = hasher.finalize()
        if overlapCacheValid && fingerprint == overlapCacheKey { return overlapCacheValue }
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
        // 曲面体参与重叠估算（包围球近似）：与他对象方块中心/曲面体中心比距
        let curvedObjects = objects.filter { $0.isCurved }
        for curvedObject in curvedObjects {
            guard let spec = curvedObject.curved else { continue }
            let center = objectNodePosition(curvedObject)
            for item in centers where item.objectID != curvedObject.id {
                if (item.center - center).length < spec.boundingRadius + 0.5 {
                    count += 1
                }
            }
            for other in curvedObjects where other.id.uuidString > curvedObject.id.uuidString {
                guard let otherSpec = other.curved else { continue }
                if (objectNodePosition(other) - center).length
                    < spec.boundingRadius + otherSpec.boundingRadius {
                    count += 1
                }
            }
        }
        overlapCacheKey = fingerprint
        overlapCacheValid = true
        overlapCacheValue = count
        return count
    }

    // MARK: 撤销/保存基础设施

    private func pushUndo() {
        undoStack.append(makeSnapshot())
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
        redoStack.append(makeSnapshot())
        restoreSnapshot(snap)
        refreshUndoFlags()
        bumpAndSave()
    }
    func redo() {
        markAnimated(0.3)
        guard let snap = redoStack.popLast() else { return }
        undoStack.append(makeSnapshot())
        restoreSnapshot(snap)
        refreshUndoFlags()
        bumpAndSave()
    }

    // MARK: 对象管理

    private func nextObjectName() -> String {
        var n = objects.count + 1
        while objects.contains(where: { $0.name == "对象\(n)" }) { n += 1 }
        return "对象\(n)"
    }

    /// 新建空白对象：不自动在固定位置生成第一块。
    /// 自动选中并切到「添加」模式，用户点选的位置（底板/已有物体表面）
    /// 即为该对象的第一个方块（少爷 2026-12-26 要求）。
    func addObject() {
        pushUndo()
        let object = PolyObject(name: nextObjectName(),
                                colorIndex: selectedColor,
                                blocks: [])
        objects.append(object)
        selectedObjectID = object.id
        mode = .add
        bumpAndSave()
        toast = "已新建空对象「\(object.name)」，点底板或已有物体表面，你点的位置就是第一块"
        Haptics.tap()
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

    /// 添加曲面体对象（圆柱/球/圆台/圆环/空心管道），与方块对象同级
    func addCurvedObject(kind: CurvedKind) {
        pushUndo()
        var object = PolyObject(name: kind.rawValue,
                                colorIndex: selectedColor,
                                blocks: [])
        object.curved = CurvedSpec.defaults(for: kind)
        objects.append(object)
        selectedObjectID = object.id
        markAnimated(0.3)
        bumpAndSave()
        toast = "已添加\(kind.rawValue)，可在面板调尺寸、锁定后拼合"
    }

    /// 滑杆调曲面体尺寸前调用一次，记入撤销栈（手势开始时）
    func beginUndoableEdit() {
        pushUndo()
    }

    /// 更新曲面体参数（滑杆连续调用，不逐 tick 入撤销栈；锁定拦截）
    func updateCurvedSpec(id: UUID, spec: CurvedSpec) {
        guard let idx = objects.firstIndex(where: { $0.id == id }),
              objects[idx].isCurved else { return }
        if objects[idx].locked {
            toast = "「\(objects[idx].name)」已锁定，先解锁再调尺寸"
            return
        }
        objects[idx].curved = spec.clamped
        revision += 1
        pendingSaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.save() }
        pendingSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func deleteObject(id: UUID) {
        guard objects.contains(where: { $0.id == id }) else { return }
        pushUndo()
        objects.removeAll { $0.id == id }
        if selectedObjectID == id {
            selectedObjectID = objects.first?.id
        }
        if validateSectionConsistency() {
            toast = "对象已删除，依附它的截面点与截面已同步清除"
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
        let wasEmpty = objects[idx].isEmpty
        pushUndo()
        let color = autoColorByLayer ? ((y % Palette.count) + Palette.count) % Palette.count : selectedColor
        objects[idx].blocks.append(CubeBlock(x: x, y: y, z: z, colorIndex: color))
        if wasEmpty {
            toast = "第一块已放在你点的位置，继续点相邻面往上搭"
        }
        markAnimated(0.18)
        bumpAndSave()
    }

    /// 空对象第一块落在用户点选处：把目标世界中心换算回该对象局部格坐标。
    /// 点已有物体表面时由 SceneKit 层算出相邻格的世界中心传入。
    @discardableResult
    func placeFirstBlockInSelectedEmptyObject(worldCenter: Vec3) -> Bool {
        guard let object = selectedObject, object.isEmpty else { return false }
        if object.locked {
            toast = "「\(object.name)」已锁定，先解锁再放第一块"
            return true
        }
        // 世界中心 -> 局部中心：local = centroid + R^T (world - nodePos)
        let localCenter = object.centroid
            + object.rotation.applyTranspose(worldCenter - objectNodePosition(object))
        let x = Int((localCenter.x - 0.5).rounded())
        let y = max(0, Int((localCenter.y - 0.5).rounded()))
        let z = Int((localCenter.z - 0.5).rounded())
        addBlock(objectID: object.id, x: x, y: y, z: z)
        return true
    }

    /// 点底板：在选中对象对应列向上叠（该列已有块则叠到顶）
    func addBlockOnFloor(cellX: Int, cellZ: Int) {
        guard let object = selectedObject else {
            toast = "先新建或选中一个对象"
            return
        }
        if object.isCurved {
            toast = "曲面体不能加方块；新建方块对象或选中方块对象再搭"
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
        // 删空对象/删光全部实体时，截面点与截面同步清理不留孤立标记
        if validateSectionConsistency() {
            toast = "物体已删空，截面点与截面已同步清除"
        }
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
        resetSectionState()
        markAnimated(0.3)
        bumpAndSave()
        toast = "已清空全部对象，截面点与截面已同步清除"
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
        guard let idx = objects.firstIndex(where: { $0.id == objectID }) else { return }
        if objects[idx].isCurved {
            // 曲面体绕轴 90°：累加姿态角（节点补间动画）
            pushUndo()
            switch axis {
            case 0: objects[idx].euler.x += 90
            case 1: objects[idx].euler.y += 90
            default: objects[idx].euler.z += 90
            }
            markAnimated(0.35)
            bumpAndSave()
            return
        }
        guard !objects[idx].blocks.isEmpty else {
            toast = "空对象先放第一块，再旋转/翻转"
            return
        }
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
        guard let idx = objects.firstIndex(where: { $0.id == objectID }) else { return }
        if objects[idx].isCurved {
            // 曲面体多为轴对称：镜像等效为绕垂直轴转 180°
            // （圆台上下翻即倒置，圆柱/球/圆环/管道外观不变但姿态记录）
            pushUndo()
            switch axis {
            case 0: objects[idx].euler.z += 180
            case 1: objects[idx].euler.x += 180
            default: objects[idx].euler.x += 180
            }
            markAnimated(0.35)
            bumpAndSave()
            return
        }
        guard !objects[idx].blocks.isEmpty else {
            toast = "空对象先放第一块，再旋转/翻转"
            return
        }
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
        pickedPointOwners = []
        sectionOffset = 0
        sectionAngle = 0
        sectionRotation = 0
        sectionDragIndex = 2
        flipSide = false
        mode = .sectionPick
        toast = kind == .threePoint ? "依次点 3 个顶点/面心定截面" : "依次点 2 个点定截面"
        revision += 1
    }

    func clearSection() {
        sectionKind = .off
        pickedPoints = []
        pickedPointOwners = []
        sectionOffset = 0
        sectionAngle = 0
        sectionRotation = 0
        sectionDragReadout = ""
        flipSide = false
        if mode == .sectionPick { mode = .view }
        revision += 1
    }

    func undoLastPick() {
        guard !pickedPoints.isEmpty else { return }
        pickedPoints.removeLast()
        if !pickedPointOwners.isEmpty { pickedPointOwners.removeLast() }
        mode = .sectionPick
        revision += 1
    }

    /// 吸附到半格网格后加入选点（重复点忽略）；选满自动切回查看模式
    func addPickedPoint(_ worldPoint: Vec3, ownerID: UUID? = nil) {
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
        pickedPointOwners.append(ownerID)
        if pickedPoints.count >= needed {
            if threePointsCollinear {
                toast = "三点共线定不出平面，撤销一点重选"
                mode = .sectionPick
            } else {
                mode = .view
                toast = "截面已生成：拖粉色圆球旋转、拖箭头平移，或用控制台滑杆"
                wakeSectionHandles()
            }
        } else {
            toast = "已选 \(pickedPoints.count)/\(needed) 点"
        }
        revision += 1
    }

    // MARK: 拼合动画（分散 -> 拼合，自动播放/拖动进度/调速）

    /// 保存当前各对象位姿为分散起点（之后把对象拼到一起再播放）
    func captureAssemblyStart() {
        guard hasSolidObject else {
            toast = "还没有实体对象，先搭好再保存起点"
            return
        }
        capturedStartPoses = Dictionary(uniqueKeysWithValues: objects.filter { !$0.isEmpty }.map {
            ($0.id, ObjectPose(offset: $0.offset, euler: $0.euler))
        })
        toast = "已保存当前位姿为分散起点，拼好后点「播放拼合动画」"
        revision += 1
    }

    func clearCapturedStart() {
        capturedStartPoses = [:]
        toast = "已清除手动起点，播放时将自动散开"
        revision += 1
    }

    /// 开始拼合演示：终点=当前位姿；起点=手动保存的位姿，
    /// 没有手动起点（或对象对不上）则按顺序绕圈自动散开并略旋转。
    /// 默认自动播放；演示期间编辑禁用、截面暂时隐藏，退出后恢复。
    func startAssemblyAnimation() {
        // 空对象不参与演示（无实体、也不占错峰名额）
        let solidObjects = objects.filter { !$0.isEmpty }
        guard !solidObjects.isEmpty else {
            toast = "还没有实体对象，无法播放拼合动画"
            return
        }
        assemblyEndPoses = Dictionary(uniqueKeysWithValues: solidObjects.map {
            ($0.id, ObjectPose(offset: $0.offset, euler: $0.euler))
        })
        assemblyOrder = solidObjects.map { $0.id }
        var starts: [UUID: ObjectPose] = [:]
        for (index, object) in solidObjects.enumerated() {
            if let captured = capturedStartPoses[object.id] {
                starts[object.id] = captured
            } else {
                // 黄金角绕圈散开，避免对象互相重叠；略抬高并转一个角度，
                // 拼合时同时落下+转正，过程连贯
                let angle = Double(index) * 2.399963
                let radius = solidObjects.count == 1 ? 3.5 : 3.6 + Double(index % 3) * 1.1
                let scatter = Vec3(cos(angle) * radius,
                                   0.9 + Double(index % 3) * 0.7,
                                   sin(angle) * radius)
                let spin = Vec3(Double((index % 3) - 1) * 18,
                                Double(index % 2 == 0 ? 42 : -42),
                                Double((index % 2) * 24 - 12))
                starts[object.id] = ObjectPose(
                    offset: object.offset + scatter,
                    euler: object.euler + spin)
            }
        }
        assemblyStartPoses = starts
        assemblyProgress = 0
        assemblyActive = true
        assemblyPlaying = true
        assemblySession += 1
        mode = .view
        revision += 1
        toast = "拼合动画逐个顺序播放，可拖动进度、调速度；编辑已暂停"
    }

    func toggleAssemblyPlay() {
        guard assemblyActive else { return }
        if assemblyPlaying {
            assemblyPlaying = false
        } else {
            if assemblyProgress >= 0.999 { assemblyProgress = 0 }
            assemblyPlaying = true
        }
    }

    func restartAssembly() {
        guard assemblyActive else { return }
        assemblyProgress = 0
        assemblyPlaying = true
    }

    /// 拖动进度条 scrub（暂停播放，松手不自动续播，由用户点播放）
    func scrubAssembly(to progress: Double) {
        guard assemblyActive else { return }
        assemblyPlaying = false
        assemblyProgress = min(1, max(0, progress))
    }

    /// 退出演示，对象平滑回到拼合位姿，截面恢复显示
    func endAssemblyAnimation() {
        guard assemblyActive else { return }
        assemblyActive = false
        assemblyPlaying = false
        assemblyProgress = 0
        markAnimated(0.35)
        revision += 1
        toast = "已退出拼合演示"
    }

    /// 某对象在演示进度 p 下的位姿（v7 逐个顺序拼合：时间轴按对象数
    /// 等分时间槽，前一个落位停顿后下一个才出发，不再三个同时；
    /// 拖进度时各对象状态按顺序时间轴映射，单对象行为不变）
    func assemblyPose(objectID: UUID, progress: Double) -> ObjectPose? {
        guard let start = assemblyStartPoses[objectID],
              let end = assemblyEndPoses[objectID] else { return nil }
        let index = assemblyOrder.firstIndex(of: objectID) ?? 0
        let count = max(assemblyOrder.count, 1)
        let local: Double
        if count == 1 {
            local = min(1, max(0, progress))
        } else {
            local = min(1, max(0, (progress * Double(count) - Double(index))
                                   / Self.assemblyFlightFraction))
        }
        // easeInOutCubic
        let eased = local < 0.5
            ? 4 * local * local * local
            : 1 - pow(-2 * local + 2, 3) / 2
        return ObjectPose(offset: start.offset.lerped(to: end.offset, t: eased),
                          euler: start.euler.lerped(to: end.euler, t: eased))
    }

    // MARK: 自动拼合求解（v9）
    //
    // 后台搜索无重叠拼法（包围盒表面积最少为先、体积最小为次），
    // 试错过程不展示，
    // 界面只显示简洁等待状态；算出后播放一般拼合动画，
    // 对象逐个飞入正确位置。结果可撤销。

    func startAutoAssemblySolve() {
        guard !solverRunning, !assemblyActive else { return }
        let pieces = objects.filter { !$0.isCurved && !$0.blocks.isEmpty }
        let curvedCount = objects.filter { $0.isCurved }.count
        guard pieces.count >= 2 else {
            toast = curvedCount > 0
                ? "自动拼合只算方块多面体，曲面体不参与；至少需要 2 个方块对象"
                : "至少需要 2 个方块多面体才能自动拼合"
            return
        }
        let total = pieces.reduce(0) { $0 + $1.blocks.count }
        guard total <= 96 else {
            toast = "方块太多（\(total) 块），自动拼合暂支持 96 块以内，先拆分再试"
            return
        }
        let input: [(id: UUID, cells: [Int3])] = pieces.map {
            ($0.id, $0.blocks.map { Int3($0.x, $0.y, $0.z) })
        }
        let fingerprint: [UUID: Set<Int3>] = Dictionary(
            input.map { ($0.id, Set($0.cells)) },
            uniquingKeysWith: { first, _ in first })
        let options = AssemblySolverOptions(
            allowMirror: solverAllowMirror,
            timeLimit: total <= 64 ? 3.0 : 5.0)
        let token = SolverCancelToken()
        solverToken = token
        solverGeneration += 1
        let generation = solverGeneration
        solverRunning = true
        solverResultText = ""
        toast = curvedCount > 0
            ? "正在计算拼法…（曲面体不参与，保持不动）"
            : "正在计算拼法…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = AssemblySolver.solve(pieces: input,
                                              options: options,
                                              token: token)
            DispatchQueue.main.async {
                guard let self, generation == self.solverGeneration else { return }
                self.solverRunning = false
                self.solverToken = nil
                guard !token.cancelled, let result else {
                    self.toast = "已取消自动拼合"
                    return
                }
                // 求解期间模型被改过则不应用，避免拼错
                let unchanged = fingerprint.allSatisfy { id, cells in
                    guard let object = self.object(id: id) else { return false }
                    return Set(object.blocks.map { Int3($0.x, $0.y, $0.z) }) == cells
                }
                guard unchanged else {
                    self.toast = "计算期间模型已修改，请重新点自动拼合"
                    return
                }
                self.applySolverResult(result)
            }
        }
    }

    func cancelAutoAssemblySolve() {
        solverToken?.cancel()
        solverGeneration += 1
        solverRunning = false
        solverToken = nil
        toast = "已取消自动拼合"
    }

    /// 应用求解结果：先记撤销，再把对象设到求解位姿，
    /// 最后以当前位姿为起点播放逐个飞入的一般拼合动画。
    private func applySolverResult(_ result: AssemblySolverResult) {
        pushUndo()
        var startPoses: [UUID: ObjectPose] = [:]
        var endPoses: [UUID: ObjectPose] = [:]
        var order: [UUID] = []
        for placement in result.placements {
            guard let idx = objects.firstIndex(where: { $0.id == placement.pieceID }),
                  !objects[idx].blocks.isEmpty else { continue }
            let oldCentroid = objects[idx].centroid
            let originalCells = objects[idx].blocks.map { Int3($0.x, $0.y, $0.z) }
            // 镜像朝向：先把方块坐标镜像（F=diag(-1,1,1)），
            // 姿态旋转 R = M·F 为正常旋转，可用欧拉角表示；可撤销
            if placement.mirrored {
                objects[idx].blocks = objects[idx].blocks.map {
                    CubeBlock(id: $0.id, x: -$0.x, y: $0.y, z: $0.z,
                              colorIndex: $0.colorIndex)
                }
            }
            let rotation = Self.rotationMatrix(from: placement.matrix,
                                               mirrored: placement.mirrored)
            let euler = Self.eulerDegrees(for: rotation,
                                          near: objects[idx].euler)
            // 用第一块对齐求 offset：落位格点 = M·b - min(M·全部格点) + anchor
            let first = objects[idx].blocks[0]
            let m = placement.matrix
            func transform(_ p: Int3) -> Int3 {
                Int3(m[0] * p.x + m[1] * p.y + m[2] * p.z,
                     m[3] * p.x + m[4] * p.y + m[5] * p.z,
                     m[6] * p.x + m[7] * p.y + m[8] * p.z)
            }
            let transformedAll = originalCells.map(transform)
            let tMin = Int3(transformedAll.map { $0.x }.min() ?? 0,
                            transformedAll.map { $0.y }.min() ?? 0,
                            transformedAll.map { $0.z }.min() ?? 0)
            let firstCell = transform(originalCells[0]) - tMin + placement.anchor
            let desired = Vec3(Double(firstCell.x) - Double(result.dims.x) / 2 + 0.5,
                               Double(firstCell.y) + 0.5,
                               Double(firstCell.z) - Double(result.dims.z) / 2 + 0.5)
            let centroid = objects[idx].centroid
            let offset = desired - worldFromLocal(centroid)
                - rotation.apply(first.localCenter - centroid)
            // 起点位姿按新质心修正，动画起点视觉位置不跳
            startPoses[placement.pieceID] = ObjectPose(
                offset: objects[idx].offset
                    + worldFromLocal(oldCentroid) - worldFromLocal(centroid),
                euler: objects[idx].euler)
            endPoses[placement.pieceID] = ObjectPose(offset: offset, euler: euler)
            order.append(placement.pieceID)
            objects[idx].offset = offset
            objects[idx].euler = euler
        }
        assemblyStartPoses = startPoses
        assemblyEndPoses = endPoses
        assemblyOrder = order
        assemblyProgress = 0
        assemblyActive = true
        assemblyPlaying = true
        assemblySession += 1
        mode = .view

        let sizeText = "\(result.dims.x)×\(result.dims.y)×\(result.dims.z)"
        var text: String
        if result.perfect {
            text = result.isCube
                ? "拼成正方体 \(sizeText)，无空缺、无重叠"
                : "拼成长方体 \(sizeText)，无空缺、无重叠"
            if result.timedOut {
                text += "（限时内当前最优，未证明表面积最小）"
            }
        } else {
            text = "拼成 \(sizeText)，空缺 \(result.gaps) 格、无重叠"
            if result.usedFallback {
                text += result.timedOut
                    ? "（限时内没找到更紧凑拼法，先并排拼好）"
                    : "（没找到更紧凑的完整拼法）"
            } else if result.timedOut {
                text += "（限时内找到的当前最优）"
            }
        }
        solverResultText = text
        toast = text + "，逐个拼合中，可撤销"
        bumpAndSave()
    }

    /// 朝向矩阵 M（行优先）→ 姿态旋转矩阵（镜像时 R = M·F）
    private static func rotationMatrix(from matrix: [Int],
                                       mirrored: Bool) -> Mat3 {
        // 列 j = M 的第 j 列（基向量 e_j 的像）。
        // 镜像时 R = M·F（F=diag(-1,1,1)）：第一列整体取反，其余不变，
        // 这样 R·(F·b 差) = M·(b 差)，落位格点精确对应。
        func column(_ j: Int) -> Vec3 {
            let v = Vec3(Double(matrix[j]), Double(matrix[3 + j]),
                         Double(matrix[6 + j]))
            return (mirrored && j == 0) ? Vec3(-v.x, -v.y, -v.z) : v
        }
        return Mat3(c0: column(0), c1: column(1), c2: column(2))
    }

    /// 旋转矩阵 → 欧拉角（度，90° 整数倍），取离当前姿态最近的表示，
    /// 动画转角最小。约定与 Mat3(eulerDegrees:) 一致（q=qY·qX·qZ）。
    private static func eulerDegrees(for rotation: Mat3,
                                     near current: Vec3) -> Vec3 {
        var best = Vec3.zero
        var bestCost = Double.greatestFiniteMagnitude
        for x in [0.0, 90, 180, 270] {
            for y in [0.0, 90, 180, 270] {
                for z in [0.0, 90, 180, 270] {
                    let candidate = Vec3(x, y, z)
                    let m = Mat3(eulerDegrees: candidate)
                    let targets = [rotation.c0, rotation.c1, rotation.c2]
                    let sources = [m.c0, m.c1, m.c2]
                    var matches = true
                    for i in 0..<3 {
                        if abs(sources[i].x - targets[i].x) > 0.01
                            || abs(sources[i].y - targets[i].y) > 0.01
                            || abs(sources[i].z - targets[i].z) > 0.01 {
                            matches = false
                            break
                        }
                    }
                    guard matches else { continue }
                    func diff(_ a: Double, _ b: Double) -> Double {
                        var d = abs(a - b).truncatingRemainder(dividingBy: 360)
                        if d > 180 { d = 360 - d }
                        return d
                    }
                    let cost = diff(x, current.x) + diff(y, current.y)
                        + diff(z, current.z)
                    if cost < bestCost {
                        bestCost = cost
                        best = candidate
                    }
                }
            }
        }
        return best
    }

    // MARK: 题卡（保存/打开/删除/重命名，含截面与相机视角）

    private var cardsURL: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return dir.appendingPathComponent("cards-v1.json")
    }


    // MARK: 存档清洗（v9.1 启动加固）
    /// 旧存档/异常数据清洗：非有限数、超大坐标、重复 ID、超量方块
    /// 一律钳制/去重/截断，杜绝首帧 SceneKit 同步时崩溃或看门狗杀进程。
    static func sanitizedObjects(_ input: [PolyObject]) -> [PolyObject] {
        func finite(_ v: Double, _ limit: Double) -> Double {
            v.isFinite ? min(limit, max(-limit, v)) : 0
        }
        var seenObjects = Set<UUID>()
        var seenBlocks = Set<UUID>()
        var totalBlocks = 0
        var result: [PolyObject] = []
        for var object in input.prefix(64) {
            if seenObjects.contains(object.id) { object.id = UUID() }
            seenObjects.insert(object.id)
            object.colorIndex = ((object.colorIndex % Palette.count) + Palette.count) % Palette.count
            object.offset = Vec3(finite(object.offset.x, 64),
                                 finite(object.offset.y, 64),
                                 finite(object.offset.z, 64))
            object.euler = Vec3(finite(object.euler.x, 3600),
                                finite(object.euler.y, 3600),
                                finite(object.euler.z, 3600))
            if var spec = object.curved {
                spec.radius = finite(spec.radius, 10)
                spec.secondaryRadius = finite(spec.secondaryRadius, 10)
                spec.height = finite(spec.height, 20)
                object.curved = spec.clamped
                object.blocks = []
            } else {
                var blocks: [CubeBlock] = []
                for var block in object.blocks {
                    if totalBlocks >= 2000 { break }
                    if seenBlocks.contains(block.id) { block.id = UUID() }
                    seenBlocks.insert(block.id)
                    block.x = min(64, max(-64, block.x))
                    block.y = min(64, max(-64, block.y))
                    block.z = min(64, max(-64, block.z))
                    block.colorIndex = ((block.colorIndex % Palette.count) + Palette.count) % Palette.count
                    blocks.append(block)
                    totalBlocks += 1
                }
                object.blocks = blocks
            }
            result.append(object)
        }
        return result
    }

    private var cardsLoaded = false
    func loadCardsIfNeeded() {
        guard !cardsLoaded else { return }
        cardsLoaded = true
        DispatchQueue.main.async { [weak self] in self?.loadCards() }
    }

    private func loadCards() {
        if let data = Self.readCapped(cardsURL),
           let decoded = try? JSONDecoder().decode([SavedCard].self, from: data) {
            cards = Array(decoded.prefix(100)).map { card in
                var c = card
                c.objects = Self.sanitizedObjects(card.objects)
                c.gridSize = min(12, max(4, card.gridSize))
                return c
            }.sorted { $0.createdAt > $1.createdAt }
        }
    }

    private func saveCards() {
        if let data = try? JSONEncoder().encode(cards) {
            try? data.write(to: cardsURL, options: .atomic)
        }
    }

    private var currentSectionState: SectionState {
        SectionState(kindRaw: sectionKind.rawValue,
                     pickedPoints: pickedPoints,
                     pickedPointOwners: pickedPointOwners,
                     offset: sectionOffset, angle: sectionAngle,
                     axisChoice: axisChoice, axisPosition: axisPosition,
                     flipSide: flipSide, showPlane: showSectionPlane,
                     rotation: sectionRotation, dragIndex: sectionDragIndex)
    }

    /// 保存题卡第一步：记下名称/来源，请求 SceneKit 层回填当前相机位姿；
    /// 相机回填后由 completeSaveCard 真正落盘（保证视角真实）。
    func beginSaveCard(name: String, note: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            toast = "题卡名称不能为空"
            return
        }
        guard hasSolidObject else {
            toast = "当前没有实体对象，先搭好立体再存题卡"
            return
        }
        pendingCardName = trimmed
        pendingCardNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        cameraCaptureRequest += 1
    }

    /// SceneKit 层捕获到相机位姿后回调，完成题卡保存
    func completeSaveCard(camera: CameraPose?) {
        guard let name = pendingCardName else { return }
        pendingCardName = nil
        let card = SavedCard(id: UUID(), name: name, note: pendingCardNote,
                             createdAt: Date(), objects: objects,
                             gridSize: gridSize, selectedObjectID: selectedObjectID,
                             section: currentSectionState, camera: camera)
        cards.insert(card, at: 0)
        saveCards()
        toast = "题卡「\(name)」已保存"
        Haptics.success()
    }

    /// 打开题卡：恢复对象/截面/相机；先入撤销栈，可撤销回打开前状态
    func openCard(_ card: SavedCard) {
        pushUndo()
        objects = Self.sanitizedObjects(card.objects)
        gridSize = min(12, max(4, card.gridSize))
        selectedObjectID = card.selectedObjectID.flatMap { id in
            objects.contains(where: { $0.id == id }) ? id : objects.first?.id
        } ?? objects.first?.id
        sectionKind = SectionKind(rawValue: card.section.kindRaw) ?? .off
        pickedPoints = card.section.pickedPoints
        pickedPointOwners = card.section.pickedPointOwners
        sectionOffset = card.section.offset
        sectionAngle = card.section.angle
        axisChoice = card.section.axisChoice
        axisPosition = card.section.axisPosition
        flipSide = card.section.flipSide
        showSectionPlane = card.section.showPlane
        sectionRotation = card.section.rotation ?? 0
        sectionDragIndex = card.section.dragIndex ?? 2
        mode = .view
        validateSectionConsistency()
        if let camera = card.camera {
            cameraRestorePose = camera
            cameraRestoreRequest += 1
        }
        markAnimated(0.4)
        bumpAndSave()
        toast = "已打开题卡「\(card.name)」（可撤销回到打开前）"
    }

    func deleteCard(id: UUID) {
        cards.removeAll { $0.id == id }
        saveCards()
        toast = "题卡已删除"
    }

    func renameCard(id: UUID, name: String, note: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = cards.firstIndex(where: { $0.id == id }) else { return }
        cards[idx].name = trimmed
        cards[idx].note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        saveCards()
        toast = "题卡已更新"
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

    /// 读文件并限大小：异常大文件视为损坏，隔离改名后降级空场景，
    /// 绝不让坏存档拖垮启动（v9.2 启动自检降级）
    static func readCapped(_ url: URL, limit: Int = 5_000_000) -> Data? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else { return nil }
        if size.intValue > limit {
            let bad = url.appendingPathExtension("bad")
            try? FileManager.default.removeItem(at: bad)
            try? FileManager.default.moveItem(at: url, to: bad)
            return nil
        }
        return try? Data(contentsOf: url)
    }

    private func load() {
        if let data = Self.readCapped(saveURL),
           let state = try? JSONDecoder().decode(SavedStateV2.self, from: data) {
            objects = Self.sanitizedObjects(state.objects)
            gridSize = min(12, max(4, state.gridSize))
            selectedObjectID = state.selectedObjectID
            return
        }
        // v1 迁移：全部方块变成一个对象
        if let data = Self.readCapped(legacyURL),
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
