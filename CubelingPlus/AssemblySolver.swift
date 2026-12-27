import Foundation

// MARK: - 自动拼合求解（v9）
//
// 用户给几个方块多面体，点「自动拼合求解」后在后台搜索：
// 把全部对象无重叠、无越界地放进一个长方体，包围盒以表面积
// 最少为先、体积最小为次（不以正方体为先，正方体只在表面积/
// 体积排序自然靠前时才会被选中）。试错过程不展示，界面只显示
// 简洁等待状态；算出拼法后由 Store 播放一般拼合动画
// （逐个飞入正确位置）。
//
// 算法：
// - 每件生成 24 种正交朝向（带符号置换矩阵，行列式 +1），
//   对称件按归一化格点集去重；允许镜像时再加行列式 -1 的 24 种。
// - 兜底先行：货架/贪心/并排三者取表面积最少者作上界，候选包围盒
//   只枚举能胜过它的 a≤b≤c 盒子（轴排列不影响表面积/体积/可行性），
//   按表面积升序 → 体积升序排序，棋盘格黑白染色剪枝。
// - 两遍式单盒预算：先小预算扫、超时盒大预算重试、仍超时记未决
//   （pending），找到更优解时未决盒按新上界过滤并再给一轮；
//   未决非空绝不声称已证明最优（timedOut 标注）。
// - 回溯：首空格分支——或被某件剩余多面体覆盖（同形件对称剪枝），
//   或（有空缺额度时）留作空缺；空腔连通域剪枝（预算紧时才启用）。
// - 例题训练集 solver-training/ 200 例回归（改求解器必跑）。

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
        var parityDiff: Int        // 棋盘格黑白差（朝向/平移只能取 ± 此值）
        var connected: Bool        // 格点是否面连通（空腔剪枝前提）
    }

    private final class Context {
        let deadline: Date
        let nodeLimit: Int
        let token: SolverCancelToken
        var nodes = 0
        var aborted = false
        var timedOut = false
        var boxDeadline: Date? = nil   // 单盒预算（两遍式：先小预算扫、再重试）
        var boxAborted = false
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
                let now = Date()
                if nodes > nodeLimit || now > deadline {
                    aborted = true; timedOut = true; return false
                }
                if let boxDeadline, now > boxDeadline {
                    boxAborted = true; return false
                }
            }
            return !aborted && !boxAborted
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

        // 兜底拼法：货架/贪心/并排三者取表面积最少（其次体积最小）者，
        // 保证总有结果，并作为候选盒的表面积上界——只枚举能胜过它的盒子。
        // （旧版只并排堆叠 + 体积上限会把表面积更小的带空隙盒排除在外，
        //   例：5 根 5 格长条应选 5×2×3 带 5 空缺 S=62，而非 5×1×5 S=70。）
        var best = bestFallback(pieces: pieces, total: total)
        var bestIsSearch = false
        let (candidates, truncated) = candidateBoxes(
            pieces: pieces, total: total,
            bestSurface: surfaceArea(best.dims), bestVolume: volume(best.dims))

        // 两遍式：先以小预算扫候选盒尽快拿到可行解（难证伪的紧盒不拖死
        // 全局），超时跳过的更优盒子用剩余时间以大预算重试，争取证明最优。
        var queue = candidates
        var retry: [Int3] = []
        var retried = Set<String>()
        var pending: [Int3] = []   // 重试仍超时的更优盒子，未决不得遗忘
        var boxesTried = 0
        func key(_ d: Int3) -> String { "\(d.x),\(d.y),\(d.z)" }
        while !queue.isEmpty {
            if ctx.aborted || token.cancelled { break }
            let dims = queue.removeFirst()
            if surfaceArea(dims) > surfaceArea(best.dims)
                || (surfaceArea(dims) == surfaceArea(best.dims)
                    && volume(dims) >= volume(best.dims)) { continue }
            let isRetry = retried.contains(key(dims))
            ctx.boxAborted = false
            ctx.boxDeadline = min(ctx.deadline,
                                  Date().addingTimeInterval(isRetry ? 0.85 : 0.35))
            boxesTried += 1
            let placements = searchBox(pieces: pieces, dims: dims,
                                       total: total, ctx: ctx)
            ctx.boxDeadline = nil
            if token.cancelled || ctx.aborted { break }
            if let placements {
                let gaps = volume(dims) - total
                best = AssemblySolverResult(
                    dims: dims, placements: placements, gaps: gaps,
                    perfect: gaps == 0,
                    isCube: dims.x == dims.y && dims.y == dims.z,
                    timedOut: false, cancelled: false, usedFallback: false,
                    nodes: ctx.nodes, boxesTried: boxesTried)
                bestIsSearch = true
                func better(_ d: Int3) -> Bool {
                    surfaceArea(d) < surfaceArea(best.dims)
                        || (surfaceArea(d) == surfaceArea(best.dims)
                            && volume(d) < volume(best.dims))
                }
                pending = pending.filter(better)
                queue = retry.filter(better)
                retry = []
                if queue.isEmpty && !pending.isEmpty && Date() < ctx.deadline {
                    queue = pending
                    pending = []
                }
                continue
            }
            if ctx.boxAborted {
                if !isRetry {
                    retried.insert(key(dims))
                    retry.append(dims)
                } else {
                    pending.append(dims)
                }
            }
            if queue.isEmpty && !retry.isEmpty && Date() < ctx.deadline {
                queue = retry
                retry = []
            } else if queue.isEmpty && retry.isEmpty && !pending.isEmpty
                        && Date() < ctx.deadline {
                queue = pending
                pending = []
            }
        }

        let provenOptimal = pending.isEmpty && queue.isEmpty && retry.isEmpty
            && (bestIsSearch || !truncated) && !ctx.timedOut
        best.timedOut = !provenOptimal && !token.cancelled
        best.cancelled = token.cancelled
        best.nodes = ctx.nodes
        best.boxesTried = boxesTried
        return best
    }

    private static func volume(_ d: Int3) -> Int { d.x * d.y * d.z }

    /// 包围盒表面积 2(lw + lh + wh)，l/w/h 即 dims 的 x/y/z
    private static func surfaceArea(_ d: Int3) -> Int {
        2 * (d.x * d.y + d.x * d.z + d.y * d.z)
    }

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
        let parityDiff = cells.reduce(0) {
            $0 + ((($1.x + $1.y + $1.z) & 1) == 0 ? 1 : -1)
        }
        let cellSet = Set(cells)
        var seenCells: Set<Int3> = []
        if let first = cells.first {
            var stack = [first]
            seenCells.insert(first)
            while let c = stack.popLast() {
                for d in [Int3(1, 0, 0), Int3(-1, 0, 0), Int3(0, 1, 0),
                          Int3(0, -1, 0), Int3(0, 0, 1), Int3(0, 0, -1)] {
                    let n = c + d
                    if cellSet.contains(n) && !seenCells.contains(n) {
                        seenCells.insert(n)
                        stack.append(n)
                    }
                }
            }
        }
        return Piece(id: id, size: cells.count, orientations: orientations,
                     signature: signature, sortedExtents: sortedExtents,
                     parityDiff: parityDiff,
                     connected: seenCells.count == cells.count)
    }

    // MARK: 候选包围盒

    /// 枚举 a≤b≤c 的包围盒（轴向分配：长=c、高=a、深=b，扁平落板；
    /// 轴排列不影响表面积/体积/可行性，只枚举一种，旧版六种排列重复
    /// 搜索难证伪盒子是超时主因）。只枚举能胜过现有方案（表面积更小，
    /// 或表面积相等且体积更小）的盒子；棋盘格黑白染色剪枝排除凑不出
    /// 黑白差的盒子。返回 (候选, 是否截断)。
    private static func candidateBoxes(pieces: [Piece], total: Int,
                                       bestSurface: Int,
                                       bestVolume: Int) -> ([Int3], Bool) {
        var achievable: Set<Int> = [0]
        for piece in pieces {
            var next: Set<Int> = []
            for s in achievable {
                next.insert(s + piece.parityDiff)
                next.insert(s - piece.parityDiff)
            }
            achievable = next
        }
        func parityOk(holes: Int, a: Int, b: Int, c: Int) -> Bool {
            let diff = (a % 2 == 1 && b % 2 == 1 && c % 2 == 1) ? 1 : 0
            var hd = -holes
            while hd <= holes {
                if achievable.contains(diff - hd) { return true }
                hd += 2
            }
            return false
        }
        func fitsAll(_ sorted: [Int]) -> Bool {
            pieces.allSatisfy { piece in
                piece.orientations.contains { o in
                    let d = [o.extents.x, o.extents.y, o.extents.z].sorted()
                    return d[0] <= sorted[0] && d[1] <= sorted[1] && d[2] <= sorted[2]
                }
            }
        }
        var boxes: [Int3] = []
        var a = 1
        while 6 * a * a <= bestSurface {
            var b = a
            while 2 * (b * b + 2 * a * b) <= bestSurface {
                var c = max(b, (total + a * b - 1) / (a * b))
                while true {
                    let dims = Int3(c, a, b)
                    let surf = surfaceArea(dims), vol = volume(dims)
                    if surf > bestSurface { break }
                    if surf == bestSurface && vol >= bestVolume { break }
                    if vol >= total && parityOk(holes: vol - total, a: a, b: b, c: c)
                        && fitsAll([a, b, c]) {
                        boxes.append(dims)
                    }
                    c += 1
                }
                b += 1
            }
            a += 1
        }
        boxes.sort {
            let sa = surfaceArea($0), sb = surfaceArea($1)
            if sa != sb { return sa < sb }
            let va = volume($0), vb = volume($1)
            if va != vb { return va < vb }
            return max($0.x, $0.y, $0.z) - min($0.x, $0.y, $0.z)
                < max($1.x, $1.y, $1.z) - min($1.x, $1.y, $1.z)
        }
        return (Array(boxes.prefix(90)), boxes.count > 90)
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
            // 空缺预算宽裕或盒子大时此剪枝几乎不触发，省去洪泛开销；
            // 有不连通件时不成立（其格子可跨连通域）
            guard remainingCount > 0, vol <= 220,
                  gapsAllowed - gapsUsed < minPieceSize * 2 else { return false }
            for i in pieces.indices where !used[i] && !pieces[i].connected {
                return false
            }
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

        func recurse(remainingCount: Int, scanFrom: Int = 0) -> Bool {
            if remainingCount == 0 { return true }
            guard ctx.tick() else { return false }
            // 第一个空格
            var first = -1
            for i in scanFrom..<vol where occ[i] == 0 { first = i; break }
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
                        if recurse(remainingCount: remainingCount - 1, scanFrom: first + 1) {
                            return true
                        }
                        placements.removeLast()
                        used[pi] = false
                        for c in orientation.cells {
                            let p = anchor + c
                            occ[index(p.x, p.y, p.z)] = 0
                        }
                        if ctx.aborted || ctx.boxAborted { return false }
                    }
                }
            }
            // 分支 B：首空格留作空缺
            if gapsUsed < gapsAllowed {
                occ[first] = 2
                gapsUsed += 1
                if recurse(remainingCount: remainingCount, scanFrom: first + 1) { return true }
                gapsUsed -= 1
                occ[first] = 0
            }
            return false
        }

        return recurse(remainingCount: pieces.count) ? placements : nil
    }

    // MARK: 兜底拼法（货架 / 贪心 / 并排，取表面积最少者）

    private static func result(dims: Int3, placements: [SolverPlacement],
                               total: Int) -> AssemblySolverResult {
        AssemblySolverResult(
            dims: dims, placements: placements, gaps: volume(dims) - total,
            perfect: volume(dims) == total,
            isCube: dims.x == dims.y && dims.y == dims.z,
            timedOut: false, cancelled: false, usedFallback: true,
            nodes: 0, boxesTried: 0)
    }

    private static func bestFallback(pieces: [Piece],
                                     total: Int) -> AssemblySolverResult {
        let options = [shelfFallback(pieces: pieces, total: total),
                       greedyFallback(pieces: pieces, total: total),
                       stackingFallback(pieces: pieces, total: total)]
        return options.min {
            (surfaceArea($0.dims), volume($0.dims))
                < (surfaceArea($1.dims), volume($1.dims))
        } ?? options[0]
    }

    /// 货架式：包围盒分层分行摆放，绝不重叠
    private static func shelfFallback(pieces: [Piece],
                                      total: Int) -> AssemblySolverResult {
        var items: [(piece: Piece, orientation: Orientation)] = []
        for piece in pieces {
            let orientation = piece.orientations.min {
                (volume($0.extents), max($0.extents.x, $0.extents.y, $0.extents.z))
                    < (volume($1.extents), max($1.extents.x, $1.extents.y, $1.extents.z))
            } ?? piece.orientations[0]
            items.append((piece, orientation))
        }
        items.sort { $0.piece.size > $1.piece.size }
        let maxW = items.map { $0.orientation.extents.x }.max() ?? 1
        let targetW = max(maxW, Int(ceil(pow(Double(total), 1.0 / 3.0))) * 2)
        var x = 0, y = 0, z = 0, rowDepth = 0, layerH = 0
        var ext = Int3(0, 0, 0)
        var placements: [SolverPlacement] = []
        for item in items {
            let e = item.orientation.extents
            if x > 0 && x + e.x > targetW { x = 0; z += rowDepth; rowDepth = 0 }
            if z > 0 && z + e.z > targetW { z = 0; y += layerH; layerH = 0 }
            let anchor = Int3(x, y, z)
            placements.append(SolverPlacement(
                pieceID: item.piece.id, matrix: item.orientation.matrix,
                mirrored: item.orientation.mirrored, anchor: anchor,
                cells: item.orientation.cells.map { anchor + $0 }))
            ext = Int3(max(ext.x, x + e.x), max(ext.y, y + e.y),
                       max(ext.z, z + e.z))
            x += e.x; rowDepth = max(rowDepth, e.z); layerH = max(layerH, e.y)
        }
        return result(dims: Int3(max(ext.x, 1), max(ext.y, 1), max(ext.z, 1)),
                      placements: placements, total: total)
    }

    /// 贪心首适应：大件先行，每件选使包围盒表面积最小、其次体积最小的落点
    private static func greedyFallback(pieces: [Piece],
                                       total: Int) -> AssemblySolverResult {
        let order = pieces.indices.sorted {
            pieces[$0].size != pieces[$1].size
                ? pieces[$0].size > pieces[$1].size
                : pieces[$0].orientations.count < pieces[$1].orientations.count
        }
        var occ = Set<Int>()
        func key(_ x: Int, _ y: Int, _ z: Int) -> Int { (y * 128 + z) * 128 + x }
        var ext = Int3(0, 0, 0)
        var placements: [SolverPlacement] = []
        for pi in order {
            let piece = pieces[pi]
            var bestChoice: (orientation: Orientation, anchor: Int3,
                             ext: Int3, score: [Int])? = nil
            for orientation in piece.orientations {
                for py in 0...ext.y {
                    for pz in 0...ext.z {
                        for px in 0...ext.x {
                            var ok = true
                            for c in orientation.cells
                            where occ.contains(key(px + c.x, py + c.y, pz + c.z)) {
                                ok = false; break
                            }
                            guard ok else { continue }
                            let ne = Int3(max(ext.x, px + orientation.extents.x),
                                          max(ext.y, py + orientation.extents.y),
                                          max(ext.z, pz + orientation.extents.z))
                            let score = [surfaceArea(ne), volume(ne), py,
                                         ne.x + ne.y + ne.z, pz, px]
                            if bestChoice == nil
                                || score.lexicographicallyPrecedes(bestChoice!.score) {
                                bestChoice = (orientation, Int3(px, py, pz), ne, score)
                            }
                        }
                    }
                }
            }
            guard let choice = bestChoice else { continue }
            for c in choice.orientation.cells {
                occ.insert(key(choice.anchor.x + c.x, choice.anchor.y + c.y,
                               choice.anchor.z + c.z))
            }
            ext = choice.ext
            placements.append(SolverPlacement(
                pieceID: piece.id, matrix: choice.orientation.matrix,
                mirrored: choice.orientation.mirrored, anchor: choice.anchor,
                cells: choice.orientation.cells.map { choice.anchor + $0 }))
        }
        return result(dims: Int3(max(ext.x, 1), max(ext.y, 1), max(ext.z, 1)),
                      placements: placements, total: total)
    }

    private static func stackingFallback(pieces: [Piece],
                                         total: Int) -> AssemblySolverResult {
        var placements: [SolverPlacement] = []
        var xCursor = 0
        var maxY = 1, maxZ = 1
        for piece in pieces {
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
        return result(dims: Int3(max(xCursor, 1), maxY, maxZ),
                      placements: placements, total: total)
    }
}
