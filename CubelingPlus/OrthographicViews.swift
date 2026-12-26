import SwiftUI

/// 平面图 / 三视图：多对象合并投影。方块世界中心取整到格子后投影，
/// 任意角度旋转的对象按取整位置近似显示（3D 视图为准）。
/// 全部 Canvas 一次绘制，数据变化才重绘。

struct PlacedCell {
    var x: Int
    var y: Int
    var z: Int
    var colorIndex: Int
    var world: Vec3
}

extension StructureStore {
    func placedCells() -> [PlacedCell] {
        var cells: [PlacedCell] = []
        for object in objects {
            if let spec = object.curved {
                // 曲面体投影近似：以包围半径足迹填充格子、高度取整（3D 为准）
                let center = objectNodePosition(object)
                let cx = Int((center.x + Double(gridSize) / 2 - 0.5).rounded())
                let cz = Int((center.z + Double(gridSize) / 2 - 0.5).rounded())
                let r = Int(spec.boundingRadius.rounded())
                let levels = max(1, Int(spec.height.rounded()))
                for dx in -r...r {
                    for dz in -r...r where Double(dx * dx + dz * dz) <= spec.boundingRadius * spec.boundingRadius {
                        for y in 0..<levels {
                            cells.append(PlacedCell(
                                x: cx + dx, y: y, z: cz + dz,
                                colorIndex: object.colorIndex,
                                world: Vec3(center.x + Double(dx), Double(y) + 0.5,
                                            center.z + Double(dz))))
                        }
                    }
                }
                continue
            }
            let centers = worldCenters(object: object)
            for (block, center) in zip(object.blocks, centers) {
                cells.append(PlacedCell(
                    x: Int((center.x + Double(gridSize) / 2 - 0.5).rounded()),
                    y: Int((center.y - 0.5).rounded()),
                    z: Int((center.z + Double(gridSize) / 2 - 0.5).rounded()),
                    colorIndex: block.colorIndex,
                    world: center))
            }
        }
        return cells
    }
}

/// 建筑平面图：俯视网格，格子颜色=顶层块颜色，数字=高度
struct PlanView: View {
    @ObservedObject var store: StructureStore

    var body: some View {
        VStack(spacing: 10) {
            Text("建筑平面图（数字为高度）")
                .font(.headline)
            Canvas { context, size in
                let cells = store.placedCells()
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
                        let column = cells.filter { $0.x == x && $0.z == z }
                        if let top = column.max(by: { $0.y < $1.y }) {
                            context.fill(Path(rect.insetBy(dx: 1, dy: 1)),
                                         with: .color(Palette.color(top.colorIndex)))
                            let text = Text("\(top.y + 1)")
                                .font(.system(size: cell * 0.42, weight: .bold, design: .rounded))
                                .foregroundColor(.white)
                            context.draw(text, at: CGPoint(x: rect.midX, y: rect.midY))
                        } else {
                            context.fill(Path(rect.insetBy(dx: 1, dy: 1)),
                                         with: .color(Color.secondary.opacity(0.10)))
                        }
                        context.stroke(Path(rect), with: .color(Color.secondary.opacity(0.3)), lineWidth: 0.5)
                    }
                }
            }
            .aspectRatio(1, contentMode: .fit)
            Text("上边为后排，下边为前排；多对象合并显示")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
    }
}

private struct ProjectionView: View {
    let title: String
    let cells: [[Int?]] // row 0 在最上面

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
                                         with: .color(Color.secondary.opacity(0.07)))
                        }
                        context.stroke(Path(rect), with: .color(Color.secondary.opacity(0.28)), lineWidth: 0.5)
                    }
                }
            }
        }
    }
}

/// 主 / 左 / 俯三视图（取最靠观察者的块颜色）
struct OrthographicViews: View {
    @ObservedObject var store: StructureStore

    private var placed: [PlacedCell] { store.placedCells() }
    private var rows: Int { max((placed.map { $0.y }.max() ?? 0) + 1, 1) }

    private var frontCells: [[Int?]] {
        let cells = placed
        return (0..<rows).reversed().map { y in
            (0..<store.gridSize).map { x in
                cells.filter { $0.x == x && $0.y == y }
                    .max { $0.world.z < $1.world.z }?.colorIndex
            }
        }
    }
    private var leftCells: [[Int?]] {
        let cells = placed
        return (0..<rows).reversed().map { y in
            (0..<store.gridSize).map { z in
                cells.filter { $0.z == z && $0.y == y }
                    .min { $0.world.x < $1.world.x }?.colorIndex
            }
        }
    }
    private var topCells: [[Int?]] {
        let cells = placed
        return (0..<store.gridSize).map { z in
            (0..<store.gridSize).map { x in
                cells.filter { $0.x == x && $0.z == z }
                    .max { $0.y < $1.y }?.colorIndex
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
                Text("任意角度旋转与曲面体按取整/包围体近似投影，以 3D 视图为准")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding()
        }
    }
}
