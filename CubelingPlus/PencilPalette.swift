import SwiftUI

// MARK: - Pencil 捏合弧形工具调板（v8，原生样式）
//
// 像 iPadOS 原生捏合 Apple Pencil Pro 那样：在笔尖处弹出一段圆弧，
// 先显示最近使用的 3 个工具，沿圆弧拖动（或点中心展开钮）展开
// 全部工具，工具沿弧排列。液态玻璃、弹性展开、选中高亮、
// 悬停放大、点选执行收起、点外/再捏合收起。
//
// v8 点击冲突修复（v7 真机 Pencil 点不到工具）：
// - 不再用全屏 Color.clear 点外关闭层（它与按钮/画布手势抢事件）；
//   改为容器 simultaneousGesture 按落点距离判定点外关闭，
//   按钮点击不受影响；
// - 弧带玻璃不用 interactive glassEffect（其自带手势会吞子按钮
//   点击），只用非交互液态玻璃；
// - 每个按钮去掉独立 onHover（多个 hover 识别器与 Pencil 点按
//   冲突），改为调板级 onContinuousHover 按距离算悬停项；
// - 外部（ContentView）在调板打开时关掉画布 hitTesting，
//   CubeSCNView 的 touchesBegan/相机手势不再抢调板区域事件。
//
// 可拓展架构——工具全部数据驱动：
//   拓展方法：在 ContentView.paletteItems 数组里加一项
//   PaletteItem(id:title:icon:group:isSelected:isEnabled:action:)
//   即可，弧上自动排布（展开弧角随项数自适应），无需改本文件。
//   group 仅作语义分组（弧上按清单顺序排列，模式在前动作在后）。

/// 工具分组（语义分组，弧上按清单顺序排列）
enum PaletteGroup: CaseIterable {
    case mode    // 编辑模式
    case action  // 一次性动作
}

/// 一个工具项（数据驱动，拓展只加一项）
struct PaletteItem: Identifiable {
    let id: String
    let title: String
    let icon: String          // SF Symbol 名
    let group: PaletteGroup
    var isSelected: Bool = false
    var isEnabled: Bool = true
    let action: () -> Void
}

/// 弧带形状（环形扇区），用于弧形调板的玻璃底
private struct ArcBandShape: Shape {
    var center: CGPoint
    var radius: CGFloat
    var thickness: CGFloat
    var startAngle: Double   // 度，屏幕坐标（0=右，-90=上）
    var endAngle: Double

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let outer = radius + thickness / 2
        let inner = radius - thickness / 2
        path.addArc(center: center, radius: outer,
                    startAngle: .degrees(startAngle),
                    endAngle: .degrees(endAngle), clockwise: false)
        path.addArc(center: center, radius: inner,
                    startAngle: .degrees(endAngle),
                    endAngle: .degrees(startAngle), clockwise: true)
        path.closeSubpath()
        return path
    }
}

/// 原生式弧形工具调板。
/// - anchor：笔尖/捏合位置（画布坐标），圆弧以此为圆心弹出；
///   无位置信息时外部传画布中下部点。弧向按锚点自动翻转避边：
///   锚点靠上弧朝下、靠左右弧偏向画布内侧；左撇子默认弧偏
///   右上（避开左手腕），锚点靠右时自动镜像。
/// - onDismiss：点弧外/再捏合/点选后由外部收起。
struct PencilPaletteView: View {
    let items: [PaletteItem]
    let anchor: CGPoint
    let bounds: CGSize
    let onDismiss: () -> Void

    @State private var appeared = false
    @State private var expanded = false
    @State private var hoveredID: String?
    @State private var dragExpanded = false
    /// 最近使用工具 id（逗号分隔，持久化；原生行为：先显示最近 3 个）
    @AppStorage("paletteRecentIDs") private var recentRaw = ""

    private let toolSize: CGFloat = 54          // ≥44pt，Pencil 好点
    private let collapsedRadius: CGFloat = 98
    private let expandedRadius: CGFloat = 150

    // MARK: 最近使用

    private var recentItems: [PaletteItem] {
        let stored = recentRaw.split(separator: ",").map(String.init)
        var result: [PaletteItem] = []
        for id in stored {
            if let item = items.first(where: { $0.id == id }),
               !result.contains(where: { $0.id == id }) {
                result.append(item)
            }
        }
        // 无记录时用默认三件：查看/添加/选截面点（再以清单顺序补齐）
        for fallbackID in ["mode-查看", "mode-添加", "mode-选截面点"] {
            if result.count >= 3 { break }
            if let item = items.first(where: { $0.id == fallbackID }),
               !result.contains(where: { $0.id == fallbackID }) {
                result.append(item)
            }
        }
        for item in items where result.count < 3 {
            if !result.contains(where: { $0.id == item.id }) {
                result.append(item)
            }
        }
        return Array(result.prefix(3))
    }

    private func recordUse(_ id: String) {
        var stored = recentRaw.split(separator: ",").map(String.init)
        stored.removeAll { $0 == id }
        stored.insert(id, at: 0)
        recentRaw = stored.prefix(10).joined(separator: ",")
    }

    // MARK: 弧几何

    private var visibleItems: [PaletteItem] {
        expanded ? items : recentItems
    }

    private var radius: CGFloat {
        expanded ? expandedRadius : collapsedRadius
    }

    /// 弧中心角（度）：默认朝上偏右（左撇子避腕），
    /// 锚点靠上翻朝下，靠右镜像偏左
    private var centerAngle: Double {
        let up = anchor.y > bounds.height * 0.38
        var angle = up ? -90.0 : 90.0
        if anchor.x < bounds.width * 0.42 {
            angle += up ? 24 : -24     // 偏右上/右下
        } else if anchor.x > bounds.width * 0.72 {
            angle += up ? -24 : 24     // 靠右缘镜像偏左
        }
        return angle
    }

    /// 弧张角：折叠 3 件张 84°；展开按项数自适应，
    /// 相邻工具弧距不小于工具直径，上限 190°
    private var spanAngle: Double {
        let count = visibleItems.count
        guard count > 1 else { return 0 }
        if !expanded { return 84 }
        let step = Double(toolSize + 2) / Double(radius) * 180 / Double.pi
        return min(step * Double(count - 1), 190)
    }

    private func angle(for index: Int) -> Double {
        let count = visibleItems.count
        guard count > 1 else { return centerAngle }
        return centerAngle - spanAngle / 2
            + spanAngle * Double(index) / Double(count - 1)
    }

    /// 工具中心（未钳制）
    private func rawPosition(for index: Int) -> CGPoint {
        let a = angle(for: index) * Double.pi / 180
        return CGPoint(x: anchor.x + radius * CGFloat(cos(a)),
                       y: anchor.y + radius * CGFloat(sin(a)))
    }

    /// 整体钳制偏移：任一工具不溢出画布（留 34pt 边距）
    private var clampOffset: CGSize {
        let margin: CGFloat = 36
        var minX = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        for i in visibleItems.indices {
            let p = rawPosition(for: i)
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        if minX < margin { dx = margin - minX }
        if maxX + dx > bounds.width - margin {
            dx = bounds.width - margin - maxX
        }
        if minY < margin { dy = margin - minY }
        if maxY + dy > bounds.height - margin {
            dy = bounds.height - margin - maxY
        }
        return CGSize(width: dx, height: dy)
    }

    private var arcCenter: CGPoint {
        CGPoint(x: anchor.x + clampOffset.width,
                y: anchor.y + clampOffset.height)
    }

    private func position(for index: Int) -> CGPoint {
        let p = rawPosition(for: index)
        return CGPoint(x: p.x + clampOffset.width,
                       y: p.y + clampOffset.height)
    }

    // MARK: 视图

    var body: some View {
        ZStack {
            // 弧带玻璃底（非交互玻璃，不吞按钮点击）
            ArcBandShape(center: arcCenter, radius: radius,
                         thickness: toolSize + 16,
                         startAngle: centerAngle - spanAngle / 2 - 14,
                         endAngle: centerAngle + spanAngle / 2 + 14)
                .fill(.ultraThinMaterial)
                .overlay(
                    ArcBandShape(center: arcCenter, radius: radius,
                                 thickness: toolSize + 16,
                                 startAngle: centerAngle - spanAngle / 2 - 14,
                                 endAngle: centerAngle + spanAngle / 2 + 14)
                        .stroke(Color.white.opacity(0.35), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.22), radius: 20, y: 8)
                .opacity(appeared ? 1 : 0)
                .scaleEffect(appeared ? 1 : 0.6, anchor: UnitPoint(
                    x: bounds.width > 0 ? arcCenter.x / bounds.width : 0.5,
                    y: bounds.height > 0 ? arcCenter.y / bounds.height : 0.5))
                .allowsHitTesting(false)

            // 沿弧排列的工具
            ForEach(Array(visibleItems.enumerated()), id: \.element.id) { index, item in
                toolButton(item)
                    .position(appeared ? position(for: index) : arcCenter)
                    .opacity(appeared ? 1 : 0)
                    .animation(.spring(response: 0.42, dampingFraction: 0.72)
                        .delay(Double(index) * 0.03), value: appeared)
                    .animation(.spring(response: 0.45, dampingFraction: 0.78),
                               value: expanded)
            }

            // 中心展开/收起钮（笔尖处）：折叠时点它或沿弧拖动展开全部
            Button {
                Haptics.alignment()
                withAnimation(.spring(response: 0.45, dampingFraction: 0.78)) {
                    expanded.toggle()
                }
            } label: {
                Image(systemName: expanded ? "xmark" : "ellipsis")
                    .font(.system(size: 16, weight: .bold))
                    .frame(width: 44, height: 44)
                    .foregroundStyle(Color.primary)
                    .liquidGlass(in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(PressableStyle())
            .position(arcCenter)
            .opacity(appeared ? 1 : 0)
            .accessibilityLabel(expanded ? "收起工具" : "展开全部工具")
        }
        .frame(width: bounds.width, height: bounds.height)
        .contentShape(Rectangle())
        // 点弧外关闭：simultaneous 不抢按钮点击，按落点与弧的距离判定
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onEnded { value in
                    let p = value.location
                    let distToCenter = hypot(p.x - arcCenter.x, p.y - arcCenter.y)
                    let nearTool = visibleItems.indices.contains {
                        let tp = position(for: $0)
                        return hypot(p.x - tp.x, p.y - tp.y) <= toolSize / 2 + 10
                    }
                    let onArcBand = abs(distToCenter - radius) <= toolSize / 2 + 14
                        && distToCenter > 30
                    if !nearTool && distToCenter > 30 && !onArcBand {
                        dismiss()
                    }
                }
        )
        // 沿弧拖动展开：折叠时在弧带附近拖动超过阈值即展开全部
        .simultaneousGesture(
            DragGesture(minimumDistance: 14)
                .onChanged { value in
                    guard !expanded, !dragExpanded else { return }
                    let p = value.location
                    let dist = hypot(p.x - arcCenter.x, p.y - arcCenter.y)
                    if abs(dist - radius) <= toolSize {
                        dragExpanded = true
                        Haptics.alignment()
                        withAnimation(.spring(response: 0.45,
                                              dampingFraction: 0.78)) {
                            expanded = true
                        }
                    }
                }
                .onEnded { _ in dragExpanded = false }
        )
        // 调板级悬停：按距离算最近工具放大预览（单个识别器，不冲突）
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                var best: (id: String, dist: CGFloat)?
                for (index, item) in visibleItems.enumerated() where item.isEnabled {
                    let tp = position(for: index)
                    let dist = hypot(location.x - tp.x, location.y - tp.y)
                    if dist <= toolSize / 2 + 12,
                       best == nil || dist < best!.dist {
                        best = (item.id, dist)
                    }
                }
                hoveredID = best?.id
            case .ended:
                hoveredID = nil
            }
        }
        .onAppear {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) {
                appeared = true
            }
        }
    }

    private func toolButton(_ item: PaletteItem) -> some View {
        let hovered = hoveredID == item.id
        return Button {
            guard item.isEnabled else { return }
            Haptics.alignment()
            recordUse(item.id)
            item.action()
            dismiss()
        } label: {
            VStack(spacing: 1) {
                Image(systemName: item.icon)
                    .font(.system(size: 19, weight: .semibold))
                Text(item.title)
                    .font(.system(size: 9, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(width: toolSize, height: toolSize)
            .foregroundStyle(item.isSelected ? Color.white : Color.primary)
            .background {
                if item.isSelected {
                    Circle()
                        .fill(Color.accentColor)
                        .shadow(color: Color.accentColor.opacity(0.45),
                                radius: 8, y: 3)
                } else if hovered && item.isEnabled {
                    Circle().fill(Color.primary.opacity(0.12))
                }
            }
            .opacity(item.isEnabled ? 1 : 0.35)
            .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .disabled(!item.isEnabled)
        .scaleEffect(hovered && item.isEnabled ? 1.14 : 1.0)
        .animation(.spring(response: 0.26, dampingFraction: 0.7), value: hovered)
        .accessibilityLabel(item.title)
    }

    private func dismiss() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.84)) {
            appeared = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            onDismiss()
        }
    }
}
