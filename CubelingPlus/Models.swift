import Foundation
import SwiftUI
import UIKit

// MARK: - 调色板

enum Palette {
    /// 10 种可区分颜色（红/橙/黄/绿/青/蓝/紫/粉/棕/灰）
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
    /// 截面高亮色（品红，与调色板明显区分）
    static let sectionHighlight = UIColor(red: 1.0, green: 0.15, blue: 0.65, alpha: 1)
}

// MARK: - 数据模型

struct CubeBlock: Identifiable, Codable, Hashable {
    var id: UUID
    var x: Int   // 列（左右）
    var y: Int   // 层（高度，从 0 起）
    var z: Int   // 排（前后）
    var colorIndex: Int

    init(x: Int, y: Int, z: Int, colorIndex: Int) {
        self.id = UUID()
        self.x = x
        self.y = y
        self.z = z
        self.colorIndex = colorIndex
    }
}

enum EditMode: String, CaseIterable, Identifiable {
    case build = "搭建"
    case paint = "改色"
    case erase = "删除"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .build: return "cube.fill"
        case .paint: return "paintbrush.fill"
        case .erase: return "eraser.fill"
        }
    }
}

enum SectionAxis: String, CaseIterable, Identifiable {
    case none = "关"
    case x = "X 轴"
    case y = "Y 轴"
    case z = "Z 轴"
    var id: String { rawValue }
}

enum SectionStyle: String, CaseIterable, Identifiable {
    case hide = "隐藏一侧"
    case translucent = "半透明"
    var id: String { rawValue }
}

enum ViewTab: String, CaseIterable, Identifiable {
    case scene3D = "3D 搭建"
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

private struct SavedState: Codable {
    var blocks: [CubeBlock]
    var gridSize: Int
}

// MARK: - 状态存储

final class StructureStore: ObservableObject {
    @Published private(set) var blocks: [CubeBlock] = []
    @Published var gridSize: Int = 8 {
        didSet {
            if gridSize != oldValue {
                gridSize = min(10, max(4, gridSize))
                blocks.removeAll { $0.x >= gridSize || $0.z >= gridSize }
                sectionPosition = min(sectionPosition, Double(sectionLimit))
                bumpAndSave()
            }
        }
    }
    @Published var mode: EditMode = .build
    @Published var selectedColor: Int = 5 {
        didSet { revision += 1 }
    }
    @Published var autoColorByLayer: Bool = false {
        didSet {
            if autoColorByLayer && !oldValue {
                pushUndo()
                for i in blocks.indices {
                    blocks[i].colorIndex = blocks[i].y % Palette.count
                }
                bumpAndSave()
            }
        }
    }

    // 截面状态
    @Published var sectionAxis: SectionAxis = .none {
        didSet { sectionPosition = min(sectionPosition, Double(sectionLimit)); revision += 1 }
    }
    /// 截面位置，单位为立方体边长，范围 0...sectionLimit，步进 0.25（切在块中间时能看到截面）
    @Published var sectionPosition: Double = 4.5 {
        didSet { revision += 1 }
    }
    @Published var sectionStyle: SectionStyle = .hide {
        didSet { revision += 1 }
    }
    @Published var onlySectionLayer: Bool = false {
        didSet { revision += 1 }
    }

    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    /// 每次可见状态变化 +1，SceneKit 层据此决定是否重建节点
    @Published private(set) var revision: Int = 0

    private var undoStack: [[CubeBlock]] = []
    private var redoStack: [[CubeBlock]] = []
    let maxHeight = 10

    init() {
        load()
    }

    // MARK: 查询

    func block(atX x: Int, y: Int, z: Int) -> CubeBlock? {
        blocks.first { $0.x == x && $0.y == y && $0.z == z }
    }

    func height(atX x: Int, z: Int) -> Int {
        (blocks.filter { $0.x == x && $0.z == z }.map { $0.y }.max() ?? -1) + 1
    }

    func topBlock(atX x: Int, z: Int) -> CubeBlock? {
        blocks.filter { $0.x == x && $0.z == z }.max { $0.y < $1.y }
    }

    var currentMaxHeight: Int {
        (blocks.map { $0.y }.max() ?? -1) + 1
    }

    /// 截面滑杆上限：X/Z 轴为底板边长，Y 轴为最大层数
    var sectionLimit: Int {
        sectionAxis == .y ? maxHeight : gridSize
    }

    // MARK: 编辑

    private func pushUndo() {
        undoStack.append(blocks)
        if undoStack.count > 100 { undoStack.removeFirst() }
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

    /// 在某列顶部加一块（点底板或点立方体顶面时调用）
    func addBlock(atX x: Int, z: Int) {
        guard x >= 0, x < gridSize, z >= 0, z < gridSize else { return }
        let y = height(atX: x, z: z)
        guard y < maxHeight else { return }
        pushUndo()
        let color = autoColorByLayer ? (y % Palette.count) : selectedColor
        blocks.append(CubeBlock(x: x, y: y, z: z, colorIndex: color))
        bumpAndSave()
    }

    /// 在被点立方体的正上方加一块（该位置为空时）
    func addBlock(above block: CubeBlock) {
        let y = block.y + 1
        guard y < maxHeight, self.block(atX: block.x, y: y, z: block.z) == nil else {
            addBlock(atX: block.x, z: block.z)
            return
        }
        pushUndo()
        let color = autoColorByLayer ? (y % Palette.count) : selectedColor
        blocks.append(CubeBlock(x: block.x, y: y, z: block.z, colorIndex: color))
        bumpAndSave()
    }

    func removeBlock(id: UUID) {
        guard blocks.contains(where: { $0.id == id }) else { return }
        pushUndo()
        blocks.removeAll { $0.id == id }
        bumpAndSave()
    }

    func paintBlock(id: UUID) {
        guard let idx = blocks.firstIndex(where: { $0.id == id }),
              blocks[idx].colorIndex != selectedColor else { return }
        pushUndo()
        blocks[idx].colorIndex = selectedColor
        bumpAndSave()
    }

    func clearAll() {
        guard !blocks.isEmpty else { return }
        pushUndo()
        blocks.removeAll()
        bumpAndSave()
    }

    func loadExample() {
        pushUndo()
        var result: [CubeBlock] = []
        // 阶梯 + 塔楼示例，颜色按层区分
        let g = gridSize
        let cx = g / 2, cz = g / 2
        // 底层 5x5（裁剪到底板内）
        for x in (cx - 2)...(cx + 2) {
            for z in (cz - 2)...(cz + 2) where x >= 0 && x < g && z >= 0 && z < g {
                result.append(CubeBlock(x: x, y: 0, z: z, colorIndex: 5))
            }
        }
        // 二层 3x3
        for x in (cx - 1)...(cx + 1) {
            for z in (cz - 1)...(cz + 1) where x >= 0 && x < g && z >= 0 && z < g {
                result.append(CubeBlock(x: x, y: 1, z: z, colorIndex: 4))
            }
        }
        // 三层十字
        for (dx, dz) in [(0, 0), (1, 0), (-1, 0), (0, 1), (0, -1)] {
            let x = cx + dx, z = cz + dz
            if x >= 0 && x < g && z >= 0 && z < g {
                result.append(CubeBlock(x: x, y: 2, z: z, colorIndex: 3))
            }
        }
        // 塔尖
        if cx >= 0 && cx < g && cz >= 0 && cz < g {
            result.append(CubeBlock(x: cx, y: 3, z: cz, colorIndex: 0))
            result.append(CubeBlock(x: cx, y: 4, z: cz, colorIndex: 2))
        }
        // 侧边小楼梯
        for i in 0..<3 {
            let x = cx + 3, z = cz - 2 + i
            if x < g && z >= 0 && z < g {
                for y in 0...i {
                    result.append(CubeBlock(x: x, y: y, z: z, colorIndex: 1))
                }
            }
        }
        blocks = result
        bumpAndSave()
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(blocks)
        blocks = previous
        refreshUndoFlags()
        bumpAndSave()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(blocks)
        blocks = next
        refreshUndoFlags()
        bumpAndSave()
    }

    // MARK: 持久化

    private var saveURL: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return dir.appendingPathComponent("structure.json")
    }

    private func save() {
        let state = SavedState(blocks: blocks, gridSize: gridSize)
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: saveURL, options: .atomic)
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: saveURL),
              let state = try? JSONDecoder().decode(SavedState.self, from: data) else {
            return
        }
        blocks = state.blocks
        gridSize = min(10, max(4, state.gridSize))
    }
}
