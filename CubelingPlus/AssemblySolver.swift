import Foundation

// MARK: - 自动拼合求解（v9）
//
// 用户给几个方块多面体，点「自动拼合求解」后在后台搜索：
// 把全部对象无重叠、无越界地放进一个长方体（优先正方体、
// 其次包围盒体积最小/空缺最少）。试错过程不展示，界面只显示
// 简洁等待状态；算出拼法后由 Store 播放一般拼合动画
// （逐个飞入正确位置）。
//
// 算法：
// - 每件生成 24 种正交朝向（带符号置换矩阵，行列式 +1），
//   对称件按归一化格点集去重；允许镜像时再加行列式 -1 的 24 种。
// - 候选包围盒按「正方体优先（可选）→ 体积升序 → 空缺 →
//   长宽高差」枚举，逐个用回溯精确覆盖尝试：
//   每次取第一个空格分支——或被某件剩余多面体覆盖
//   （同形件对称剪枝），或（有空缺额度时）留作空缺。
// - 剪枝：空腔连通域小于最小剩余件的格子必然是空缺，
//   超出空缺额度即剪；首空格分支本身即强剪枝。
// - 时间/节点上限 + 可取消；超时返回当前最优（先构造的
//   并排堆叠兜底拼法，或已找到的更优盒），并如实标注，
//   绝不假装完美。无完美解时给空缺最少的已找到拼法并报空缺数。

/// 整数格点
struct Int3: Hashable, Equatable {
    var x: Int
    var y: Int
    var z: Int
    init(_ x: Int, _ y: Int, _ z: Int) { self.x = x; self.y = y; self.z = z }
    static func + (a: Int3, b: Int3) -> Int3 { Int3(a.x + b.x, a.y + b.y, a.z + b.z) }
    static func - (a: Int3, b: Int3) -> Int3 { Int3(a.x - b.x, a.y - b.y, a.z - b.z) }
}

/// 求解取消令牌（后台线程读、主线程写）
final class SolverCancelToken {
    private let lock = NSLock()
    private var flag = false
    var cancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return flag
    }
    func cancel() {
        lock.lock(); flag = true; lock.unlock()
    }
}

struct AssemblySolverOptions {
    var preferCube: Bool = true
    var allowMirror: Bool = false
    var timeLimit: Double = 3.0
    var nodeLimit: Int = 1_500_000
}

/// 一件多面体的求解落位
struct SolverPlacement {
    var pieceID: UUID
    /// 朝向矩阵（行优先 3x3 整数）：变换后格点 t = M · b
    var matrix: [Int]
    var mirrored: Bool
    /// 归一化朝向格点在包围盒中的锚点（最小角）
    var anchor: Int3
    /// 落位后在包围盒坐标系中的全部格点
    var cells: [Int3]
}

struct AssemblySolverResult {
    var dims: Int3                 // 长 × 高 × 深（x/y/z）
    var placements: [SolverPlacement]
    var gaps: Int                  // 包围盒内空缺格数
    var perfect: Bool              // gaps == 0
    var isCube: Bool
    var timedOut: Bool
    var cancelled: Bool
    var usedFallback: Bool         // 是否为并排堆叠兜底拼法
    var nodes: Int
    var boxesTried: Int
}

enum AssemblySolver {

    // MARK: 内部类型

    private struct Orientation {
        var matrix: [Int]          // 行优先
        var mirrored: Bool
        var cells: [Int3]          // 归一化（最小角为原点）
        var extents: Int3
    }

    private struct Piece {
        var id: UUID
        var size: Int
        var orientations: [Orientation]
        var signature: String      // 同形判定（朝向集指纹）
        var sortedExtents: [Int]   // 本体包围盒三边升序（装箱必要条件）
    }

    private final class Context {
        let deadline: Date
        let nodeLimit: Int
        let token: SolverCancelToken
        var nodes = 0
        var aborted = false
        var timedOut = false
        init(options: AssemblySolverOptions, token: SolverCancelToken) {
            deadline = Date().addingTimeInterval(options.timeLimit)
            nodeLimit = options.nodeLimit
            self.token = token
        }
        /// 每节点调用；返回 false 表示应中止搜索
        func tick() -> Bool {
            nodes += 1
            if nodes & 511 == 0 {
                if token.cancelled { aborted = true; return false }
                if nodes > nodeLimit || Date() > deadline {
                    aborted = true; timedOut = true; return false
                }
            }
            return !aborted
        }
    }

    // MARK: 入口

    /// pieces：(对象 id, 相对格点)。后台线程调用。
    static func solve(pieces input: [(id: UUID, cells: [Int3])],
                      options: AssemblySolverOptions,
                      token: SolverCancelToken) -> AssemblySolverResult? {
        let pieces = input.filter { !$0.cells.isEmpty }.map {
            makePiece(id: $0.id, cells: $0.cells, allowMirror: options.allowMirror)
        }
        guard !pieces.isEmpty else { return nil }
        let total = pieces.reduce(0) { $0 + $1.size }
        let ctx = Context(options: options, token: token)

        // 兜底拼法：并排堆叠（保证总有结果，超时/无更优时返回并明说）
        let fallback = stackingFallback(pieces: pieces, total: total)

        var best: AssemblySolverResult? = nil
        var boxesTried = 0
        for dims in candidateBoxes(pieces: pieces, total: total,
                                   fallbackVolume: volume(fallback.dims),
                                   preferCube: options.preferCube) {
            if ctx.aborted { break }
            // 已有结果且候选盒不更优时可停（候选已按优劣排序，
            // 但正方体优先时后面的小体积盒仍可能空缺更少，
            // 故仅在非正方体优先且体积已超过最优时停）
            if let b = best, !options.preferCube, volume(dims) > volume(b.dims) {
                break
            }
            boxesTried += 1
            if let placements = searchBox(pieces: pieces, dims: dims,
                                          total: total, ctx: ctx) {
                let gaps = volume(dims) - total
                let result = AssemblySolverResult(
                    dims: dims, placements: placements, gaps: gaps,
                    perfect: gaps == 0,
                    isCube: dims.x == dims.y && dims.y == dims.z,
                    timedOut: false, cancelled: false, usedFallback: false,
                    nodes: ctx.nodes, boxesTried: boxesTried)
                if options.preferCube {
                    // 候选顺序即偏好顺序：正方体在前、其后体积升序，
                    // 第一个找到的就是偏好最优，直接收工
                    best = result
                    break
                }
                if best == nil || gaps < (best?.gaps ?? Int.max) {
                    best = result
                }
                if gaps == 0 { break }
            }
        }

        if token.cancelled {
            var r = best ?? fallback
            r.cancelled = true
            r.nodes = ctx.nodes
            r.boxesTried = boxesTried
            return r
        }
        if var b = best {
            b.timedOut = ctx.timedOut && !b.perfect
            b.nodes = ctx.nodes
            b.boxesTried = boxesTried
            return b
        }
        var f = fallback
        f.timedOut = ctx.timedOut
        f.nodes = ctx.nodes
        f.boxesTried = boxesTried
        return f
    }

    private static func volume(_ d: Int3) -> Int { d.x * d.y * d.z }

    // MARK: 朝向生成

    private static func makePiece(id: UUID, cells: [Int3],
                                  allowMirror: Bool) -> Piece {
        var orientations: [Orientation] = []
        var seen = Set<String>()
        let perms = [[0, 1, 2], [0, 2, 1], [1, 0, 2],
                     [1, 2, 0], [2, 0, 1], [2, 1, 0]]
        let permSign = [1, -1, -1, 1, 1, -1]
        for (pi, perm) in perms.enumerated() {
            for sx in [1, -1] { for sy in [1, -1] { for sz in [1, -1] {
                let signs = [sx, sy, sz]
                let det = permSign[pi] * sx * sy * sz
                if det < 0 && !allowMirror { continue }
                // t_i = signs[i] * b[perm[i]]
                var matrix = [Int](repeating: 0, count: 9)
                for i in 0..<3 { matrix[i * 3 + perm[i]] = signs[i] }
                let transformed = cells.map { b -> Int3 in
                    let v = [b.x, b.y, b.z]
                    return Int3(signs[0] * v[perm[0]],
                                signs[1] * v[perm[1]],
                                signs[2] * v[perm[2]])
                }
                let minX = transformed.map { $0.x }.min() ?? 0
                let minY = transformed.map { $0.y }.min() ?? 0
                let minZ = transformed.map { $0.z }.min() ?? 0
                let normalized = transformed.map {
                    Int3($0.x - minX, $0.y - minY, $0.z - minZ)
                }.sorted { ($0.x, $0.y, $0.z) < ($1.x, $1.y, $1.z) }
                let key = normalized.map { "\($0.x),\($0.y),\($0.z)" }
                    .joined(separator: ";")
                if seen.contains(key) { continue }
                seen.insert(key)
                let extents = Int3((normalized.map { $0.x }.max() ?? 0) + 1,
                                   (normalized.map { $0.y }.max() ?? 0) + 1,
                                   (normalized.map { $0.z }.max() ?? 0) + 1)
                orientations.append(Orientation(matrix: matrix,
                                                mirrored: det < 0,
                                                cells: normalized,
                                                extents: extents))
            } } }
        }
        // 矮朝向优先尝试，通常更快贴合
        orientations.sort {
            ($0.extents.y, $0.extents.z, $0.extents.x)
                < ($1.extents.y, $1.extents.z, $1.extents.x)
        }
        let xs = cells.map { $0.x }, ys = cells.map { $0.y }, zs = cells.map { $0.z }
        let sortedExtents = [(xs.max() ?? 0) - (xs.min() ?? 0) + 1,
                             (ys.max() ?? 0) - (ys.min() ?? 0) + 1,
                             (zs.max() ?? 0) - (zs.min() ?? 0) + 1].sorted()
        let signature = orientations.map {
            $0.cells.map { "\($0.x),\($0.y),\($0.z)" }.joined(separator: ";")
        }.sorted().joined(separator: "|")
        return Piece(id: id, size: cells.count, orientations: orientations,
                     signature: signature, sortedExtents: sortedExtents)
    }

    // MARK: 候选包围盒

    private static func candidateBoxes(pieces: [Piece], total: Int,
                                       fallbackVolume: Int,
                                       preferCube: Bool) -> [Int3] {
        // 每边上限：典型问题 ≤16 足够；稀疏大件按其最小可能最大边放宽
        let requiredMax = pieces.map { piece in
            piece.orientations.map { max($0.extents.x, $0.extents.y, $0.extents.z) }.min() ?? 1
        }.max() ?? 1
        let dimMax = max(16, requiredMax)
        let volumeCap = min(fallbackVolume, total + 64)
        var boxes: [Int3] = []
        var seen = Set<Int3>()
        func fitsAll(_ d: Int3) -> Bool {
            let sorted = [d.x, d.y, d.z].sorted()
            return pieces.allSatisfy { piece in
                zip(piece.sortedExtents, sorted).allSatisfy { $0.0 <= $0.1 }
            }
        }
        func add(_ d: Int3) {
            guard d.x >= 1, d.y >= 1, d.z >= 1, !seen.contains(d),
                  fitsAll(d) else { return }
            seen.insert(d)
            boxes.append(d)
        }
        if preferCube {
            var side = 1
            while side * side * side < total { side += 1 }
            // 正方体优先：从最小可能边长起试 3 个尺寸
            for s in side...(side + 2) { add(Int3(s, s, s)) }
        }
        var rest: [Int3] = []
        for w in 1...dimMax {
            for h in 1...dimMax {
                if w * h > volumeCap { continue }
                for d in 1...dimMax {
                    let vol = w * h * d
                    if vol < total || vol > volumeCap { continue }
                    let dims = Int3(w, h, d)
                    if seen.contains(dims) || !fitsAll(dims) { continue }
                    rest.append(dims)
                }
            }
        }
        rest.sort {
            let va = volume($0), vb = volume($1)
            if va != vb { return va < vb }
            let spreadA = max($0.x, $0.y, $0.z) - min($0.x, $0.y, $0.z)
            let spreadB = max($1.x, $1.y, $1.z) - min($1.x, $1.y, $1.z)
            if spreadA != spreadB { return spreadA < spreadB }
            return $0.y < $1.y   // 同体积偏扁平，好摆在底板上
        }
        boxes.append(contentsOf: rest)
        return boxes
    }

    // MARK: 单盒回溯搜索

    private static func searchBox(pieces: [Piece], dims: Int3, total: Int,
                                  ctx: Context) -> [SolverPlacement]? {
        let vol = volume(dims)
        let gapsAllowed = vol - total
        guard gapsAllowed >= 0 else { return nil }
        // 0 空 / 1 已占 / 2 留作空缺
        var occ = [UInt8](repeating: 0, count: vol)
        var used = [Bool](repeating: false, count: pieces.count)
        var placements: [SolverPlacement] = []
        var gapsUsed = 0
        // 大件先试覆盖
        let order = pieces.indices.sorted { pieces[$0].size > pieces[$1].size }
        let minPieceSize = pieces.map { $0.size }.min() ?? 1

        func index(_ x: Int, _ y: Int, _ z: Int) -> Int {
            (y * dims.z + z) * dims.x + x
        }
        func coords(_ i: Int) -> Int3 {
            let x = i % dims.x
            let yz = i / dims.x
            return Int3(x, yz / dims.z, yz % dims.z)
        }

        // 空腔剪枝：连通空域小于最小剩余件 → 其中格子必然空缺
        func cavityPruned(remainingCount: Int) -> Bool {
            guard remainingCount > 0 else { return false }
            var visited = [Bool](repeating: false, count: vol)
            var forcedGaps = 0
            for start in 0..<vol where occ[start] == 0 && !visited[start] {
                var stack = [start]
                visited[start] = true
                var size = 0
                while let cur = stack.popLast() {
                    size += 1
                    let c = coords(cur)
                    let neighbors = [
                        c.x > 0 ? index(c.x - 1, c.y, c.z) : -1,
                        c.x + 1 < dims.x ? index(c.x + 1, c.y, c.z) : -1,
                        c.y > 0 ? index(c.x, c.y - 1, c.z) : -1,
                        c.y + 1 < dims.y ? index(c.x, c.y + 1, c.z) : -1,
                        c.z > 0 ? index(c.x, c.y, c.z - 1) : -1,
                        c.z + 1 < dims.z ? index(c.x, c.y, c.z + 1) : -1,
                    ]
                    for n in neighbors where n >= 0 && occ[n] == 0 && !visited[n] {
                        visited[n] = true
                        stack.append(n)
                    }
                }
                if size < minPieceSize { forcedGaps += size }
            }
            return gapsUsed + forcedGaps > gapsAllowed
        }

        func recurse(remainingCount: Int) -> Bool {
            if remainingCount == 0 { return true }
            guard ctx.tick() else { return false }
            // 第一个空格
            var first = -1
            for i in 0..<vol where occ[i] == 0 { first = i; break }
            if first < 0 { return remainingCount == 0 }
            if cavityPruned(remainingCount: remainingCount) { return false }
            let target = coords(first)

            // 分支 A：用某件剩余多面体覆盖首空格
            var triedSignatures = Set<String>()
            for pi in order where !used[pi] {
                let piece = pieces[pi]
                if triedSignatures.contains(piece.signature) { continue }
                triedSignatures.insert(piece.signature)
                for orientation in piece.orientations {
                    var triedAnchors = Set<Int3>()
                    for cell in orientation.cells {
                        let anchor = target - cell
                        if triedAnchors.contains(anchor) { continue }
                        triedAnchors.insert(anchor)
                        if anchor.x < 0 || anchor.y < 0 || anchor.z < 0
                            || anchor.x + orientation.extents.x > dims.x
                            || anchor.y + orientation.extents.y > dims.y
                            || anchor.z + orientation.extents.z > dims.z {
                            continue
                        }
                        var ok = true
                        for c in orientation.cells {
                            let p = anchor + c
                            if occ[index(p.x, p.y, p.z)] != 0 { ok = false; break }
                        }
                        guard ok else { continue }
                        for c in orientation.cells {
                            let p = anchor + c
                            occ[index(p.x, p.y, p.z)] = 1
                        }
                        used[pi] = true
                        placements.append(SolverPlacement(
                            pieceID: piece.id, matrix: orientation.matrix,
                            mirrored: orientation.mirrored, anchor: anchor,
                            cells: orientation.cells.map { anchor + $0 }))
                        if recurse(remainingCount: remainingCount - 1) {
                            return true
                        }
                        placements.removeLast()
                        used[pi] = false
                        for c in orientation.cells {
                            let p = anchor + c
                            occ[index(p.x, p.y, p.z)] = 0
                        }
                        if ctx.aborted { return false }
                    }
                }
            }
            // 分支 B：首空格留作空缺
            if gapsUsed < gapsAllowed {
                occ[first] = 2
                gapsUsed += 1
                if recurse(remainingCount: remainingCount) { return true }
                gapsUsed -= 1
                occ[first] = 0
            }
            return false
        }

        return recurse(remainingCount: pieces.count) ? placements : nil
    }

    // MARK: 兜底堆叠

    private static func stackingFallback(pieces: [Piece],
                                         total: Int) -> AssemblySolverResult {
        var placements: [SolverPlacement] = []
        var xCursor = 0
        var maxY = 1, maxZ = 1
        for piece in pieces {
            // 选最扁的朝向并排
            let orientation = piece.orientations.min {
                ($0.extents.y * $0.extents.z, $0.extents.x)
                    < ($1.extents.y * $1.extents.z, $1.extents.x)
            } ?? piece.orientations[0]
            let anchor = Int3(xCursor, 0, 0)
            placements.append(SolverPlacement(
                pieceID: piece.id, matrix: orientation.matrix,
                mirrored: orientation.mirrored, anchor: anchor,
                cells: orientation.cells.map { anchor + $0 }))
            xCursor += orientation.extents.x
            maxY = max(maxY, orientation.extents.y)
            maxZ = max(maxZ, orientation.extents.z)
        }
        let dims = Int3(max(xCursor, 1), maxY, maxZ)
        let gaps = volume(dims) - total
        return AssemblySolverResult(
            dims: dims, placements: placements, gaps: gaps,
            perfect: gaps == 0,
            isCube: dims.x == dims.y && dims.y == dims.z,
            timedOut: false, cancelled: false, usedFallback: true,
            nodes: 0, boxesTried: 0)
    }
}
