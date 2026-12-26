import SwiftUI

/// 平面图 / 三视图：全部用 Canvas 一次绘制，数据变化才重绘，
/// 不建大量 SwiftUI 子视图，块数再多也不拖帧。

/// 建筑平面图：俯视网格，格子颜色=顶层块颜色，数字=该列高度
struct PlanView: View {
    @ObservedObject var store: StructureStore

    var body: some View {
        VStack(spacing: 10) {
            Text("建筑平面图（数字为高度）")
                .font(.headline)
            Canvas { context, size in
                let n = store.gridSize
                let side = min(size.width, size.height)
                let cell = side / CGFloat(n)
                let originX = (size.width - side) / 2
                let originY = (size.height - side) / 2
                for x in 0..<n {
                    for z in 0..<n {
                        let rect = CGRect(x: originX + CGFloat(x) * cell,
                                          y: originY + CGFloat(z) * cell,
                                          width: cell, height: cell)
                        let h = store.height(atX: x, z: z)
                        if h > 0, let top = store.topBlock(atX: x, z: z) {
                            context.fill(Path(rect.insetBy(dx: 1, dy: 1)),
                                         with: .color(Palette.color(top.colorIndex)))
                            let text = Text("\(h)")
                                .font(.system(size: cell * 0.45, weight: .bold, design: .rounded))
                                .foregroundColor(.white)
                            context.draw(text, at: CGPoint(x: rect.midX, y: rect.midY))
                        } else {
                            context.fill(Path(rect.insetBy(dx: 1, dy: 1)),
                                         with: .color(Color.secondary.opacity(0.12)))
                        }
                        context.stroke(Path(rect), with: .color(Color.secondary.opacity(0.35)), lineWidth: 0.5)
                    }
                }
            }
            .aspectRatio(1, contentMode: .fit)
            Text("上边为后排（Z 小），下边为前排")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
    }
}

/// 单个正交投影面
private struct ProjectionView: View {
    let title: String
    /// columns × rows 的颜色索引矩阵，nil 为空；row 0 在最上面
    let cells: [[Int?]]

    var body: some View {
        VStack(spacing: 8) {
            Text(title).font(.headline)
            Canvas { context, size in
                let rows = cells.count
                let cols = cells.first?.count ?? 0
                guard rows > 0, cols > 0 else { return }
                let cell = min(size.width / CGFloat(cols), size.height / CGFloat(rows))
                let originX = (size.width - cell * CGFloat(cols)) / 2
                let originY = (size.height - cell * CGFloat(rows)) / 2
                for r in 0..<rows {
                    for c in 0..<cols {
                        let rect = CGRect(x: originX + CGFloat(c) * cell,
                                          y: originY + CGFloat(r) * cell,
                                          width: cell, height: cell)
                        if let colorIndex = cells[r][c] {
                            context.fill(Path(rect.insetBy(dx: 0.5, dy: 0.5)),
                                         with: .color(Palette.color(colorIndex)))
                        } else {
                            context.fill(Path(rect.insetBy(dx: 0.5, dy: 0.5)),
                                         with: .color(Color.secondary.opacity(0.08)))
                        }
                        context.stroke(Path(rect), with: .color(Color.secondary.opacity(0.3)), lineWidth: 0.5)
                    }
                }
            }
        }
    }
}

/// 主 / 左 / 俯三视图（带颜色，取最靠观察者的块颜色）
struct OrthographicViews: View {
    @ObservedObject var store: StructureStore

    private var rows: Int { max(store.currentMaxHeight, 1) }

    /// 主视图：从前向后看（z 大在前），横轴 x，纵轴 y
    private var frontCells: [[Int?]] {
        (0..<rows).reversed().map { y in
            (0..<store.gridSize).map { x in
                store.blocks
                    .filter { $0.x == x && $0.y == y }
                    .max { $0.z < $1.z }?.colorIndex
            }
        }
    }

    /// 左视图：从左向右看（x 小在前），横轴 z（后→前），纵轴 y
    private var leftCells: [[Int?]] {
        (0..<rows).reversed().map { y in
            (0..<store.gridSize).map { z in
                store.blocks
                    .filter { $0.z == z && $0.y == y }
                    .min { $0.x < $1.x }?.colorIndex
            }
        }
    }

    /// 俯视图：横轴 x，纵轴 z，颜色为顶层块
    private var topCells: [[Int?]] {
        (0..<store.gridSize).map { z in
            (0..<store.gridSize).map { x in
                store.topBlock(atX: x, z: z)?.colorIndex
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                ProjectionView(title: "主视图", cells: frontCells)
                    .frame(height: 240)
                HStack(alignment: .top, spacing: 16) {
                    ProjectionView(title: "左视图", cells: leftCells)
                        .frame(height: 240)
                    ProjectionView(title: "俯视图", cells: topCells)
                        .frame(height: 240)
                }
            }
            .padding()
        }
    }
}
