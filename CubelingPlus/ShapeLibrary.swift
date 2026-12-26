import Foundation

/// 特殊立体图形库：考公图形推理常见立体，方块拼搭实现。
/// 三棱柱/四棱锥/楔形为阶梯近似（UI 已标注），其余为精确拼搭。
struct ShapeTemplate: Identifiable {
    let id: String
    let name: String
    let icon: String
    let note: String
    let make: (Int) -> [CubeBlock] // 参数为颜色索引
}

enum ShapeLibrary {
    private static func blocks(_ coords: [(Int, Int, Int)], color: Int) -> [CubeBlock] {
        coords.map { CubeBlock(x: $0.0, y: $0.1, z: $0.2, colorIndex: color) }
    }
    private static func box(x: ClosedRange<Int>, y: ClosedRange<Int>, z: ClosedRange<Int>,
                            color: Int) -> [CubeBlock] {
        var result: [CubeBlock] = []
        for xi in x { for yi in y { for zi in z {
            result.append(CubeBlock(x: xi, y: yi, z: zi, colorIndex: color))
        } } }
        return result
    }

    static let templates: [ShapeTemplate] = [
        ShapeTemplate(id: "l", name: "L 形", icon: "l.square.fill", note: "两臂垂直") { color in
            var coords: [(Int, Int, Int)] = []
            for i in 0..<4 { coords.append((i, 0, 0)); coords.append((i, 1, 0)) }
            for i in 1..<4 { coords.append((0, 0, i)); coords.append((0, 1, i)) }
            return blocks(coords, color: color)
        },
        ShapeTemplate(id: "t", name: "T 形", icon: "t.square.fill", note: "横梁+立柱") { color in
            var coords: [(Int, Int, Int)] = []
            for i in 0..<5 { coords.append((i, 2, 1)) }
            for y in 0..<2 { coords.append((2, y, 1)) }
            for z in 0..<3 { coords.append((2, 0, z)) }
            return blocks(coords, color: color)
        },
        ShapeTemplate(id: "cross", name: "十字形", icon: "plus.square.fill", note: "三维十字") { color in
            var coords: [(Int, Int, Int)] = [(1, 1, 1)]
            for d in [-1, 1] {
                coords.append((1 + d, 1, 1))
                coords.append((1, 1 + d, 1))
                coords.append((1, 1, 1 + d))
            }
            coords.append((1, 3, 1))
            return blocks(coords, color: color)
        },
        ShapeTemplate(id: "stairs", name: "阶梯", icon: "stairs", note: "逐级升高") { color in
            var result: [CubeBlock] = []
            for step in 0..<5 {
                result += box(x: 0...2, y: 0...step, z: step...step, color: color)
            }
            return result
        },
        ShapeTemplate(id: "groove", name: "凹槽方块", icon: "square.split.2x2.fill", note: "3×3×3 挖通槽") { color in
            box(x: 0...2, y: 0...2, z: 0...2, color: color)
                .filter { !($0.x == 1 && $0.y == 2) }
        },
        ShapeTemplate(id: "notch", name: "缺角方块", icon: "square.dashed", note: "3×3×3 缺一角") { color in
            box(x: 0...2, y: 0...2, z: 0...2, color: color)
                .filter { !($0.x == 2 && $0.y == 2 && $0.z == 2) }
        },
        ShapeTemplate(id: "frame", name: "回字框", icon: "square.grid.3x3.square", note: "中空框体") { color in
            var result: [CubeBlock] = []
            for y in 0...2 {
                for x in 0...3 {
                    for z in 0...3 where x == 0 || x == 3 || z == 0 || z == 3 {
                        result.append(CubeBlock(x: x, y: y, z: z, colorIndex: color))
                    }
                }
            }
            return result
        },
        ShapeTemplate(id: "bridge", name: "桥洞形", icon: "building.columns.fill", note: "双柱+横梁") { color in
            var result = box(x: 0...0, y: 0...2, z: 0...1, color: color)
            result += box(x: 4...4, y: 0...2, z: 0...1, color: color)
            result += box(x: 0...4, y: 3...3, z: 0...1, color: color)
            return result
        },
        ShapeTemplate(id: "prism", name: "三棱柱", icon: "triangle.fill", note: "阶梯近似") { color in
            // 截面为直角三角形的阶梯近似，沿 z 拉伸
            var result: [CubeBlock] = []
            for x in 0..<4 {
                result += box(x: x...x, y: 0...(3 - x), z: 0...3, color: color)
            }
            return result
        },
        ShapeTemplate(id: "pyramid", name: "四棱锥", icon: "pyramid.fill", note: "分层近似") { color in
            var result = box(x: 0...4, y: 0...0, z: 0...4, color: color)
            result += box(x: 1...3, y: 1...1, z: 1...3, color: color)
            result.append(CubeBlock(x: 2, y: 2, z: 2, colorIndex: color))
            return result
        },
        ShapeTemplate(id: "wedge", name: "楔形斜切", icon: "triangle.righthalf.fill", note: "斜面阶梯近似") { color in
            var result: [CubeBlock] = []
            for z in 0..<4 {
                result += box(x: 0...3, y: 0...z, z: z...z, color: color)
            }
            return result
        },
        ShapeTemplate(id: "tower", name: "塔形", icon: "building.2.fill", note: "逐层收分") { color in
            var result = box(x: 0...4, y: 0...0, z: 0...4, color: color)
            result += box(x: 1...3, y: 1...1, z: 1...3, color: color)
            result += box(x: 1...3, y: 2...2, z: 1...3, color: color)
                .filter { $0.x == 1 || $0.x == 3 || $0.z == 1 || $0.z == 3 }
            result.append(CubeBlock(x: 2, y: 3, z: 2, colorIndex: color))
            return result
        }
    ]
}
