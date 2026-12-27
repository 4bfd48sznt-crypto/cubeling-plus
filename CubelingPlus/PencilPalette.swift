import SwiftUI

// MARK: - Pencil 捏合浮动工具条（v7 新增，原生 contextual palette 样式）
//
// 像 iPadOS 原生捏合 Apple Pencil Pro 那样：跟随笔尖位置弹出
// 横向胶囊浮条，一排工具图标，液态玻璃质感，弹性展开。
// 可拓展架构——工具全部数据驱动：
//
//   拓展方法：在 ContentView.paletteItems 数组里加一项
//   PaletteItem(id:title:icon:group:isSelected:isEnabled:action:)
//   即可，浮条自动排布，无需改本文件：
//   - group 不同自动加分隔线（.mode 模式组 / .action 动作组）；
//   - 一排放得下就一排紧凑排，放不下（窄屏/项太多）自动两行；
//   - 以后加第三组，只需给 PaletteGroup 加 case 并在 groups
//     顺序数组里排好序。

/// 工具分组：组间自动分隔线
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

/// 原生式浮动工具条。
/// - anchor：笔尖/捏合位置（画布坐标），浮条出现在其上方居中；
///   无位置信息时外部传画布上方居中点。内部钳制不溢出画布。
/// - onDismiss：点条外/再次捏合时由外部收起。
struct PencilPaletteView: View {
    let items: [PaletteItem]
    let anchor: CGPoint
    let bounds: CGSize
    let onDismiss: () -> Void

    @State private var appeared = false
    @State private var hoveredID: String?

    private let itemWidth: CGFloat = 58
    private let itemHeight: CGFloat = 54
    private let barPadding: CGFloat = 8
    private let dividerWidth: CGFloat = 13

    /// 按组顺序分段（空组跳过）
    private var groupedItems: [[PaletteItem]] {
        PaletteGroup.allCases.compactMap { group in
            let groupItems = items.filter { $0.group == group }
            return groupItems.isEmpty ? nil : groupItems
        }
    }

    /// 一排所需宽度
    private var oneRowWidth: CGFloat {
        let dividers = CGFloat(max(groupedItems.count - 1, 0)) * dividerWidth
        return CGFloat(items.count) * itemWidth + dividers + barPadding * 2
    }

    /// 一排放不下就两行（按组分行，模式一行、动作一行）
    private var useTwoRows: Bool {
        oneRowWidth > bounds.width - 24 && groupedItems.count > 1
    }

    private var barSize: CGSize {
        if useTwoRows {
            let widest = groupedItems.map { CGFloat($0.count) * itemWidth }.max() ?? 0
            return CGSize(width: widest + barPadding * 2,
                          height: itemHeight * 2 + barPadding * 2 + 6)
        }
        return CGSize(width: oneRowWidth,
                      height: itemHeight + barPadding * 2)
    }

    /// 浮条中心：锚点上方，钳制在画布内；
    /// 左撇子友好——锚点靠左时浮条整体右移避开左手腕区（钳制自然实现）。
    private var barCenter: CGPoint {
        let size = barSize
        let margin: CGFloat = 12
        let x = min(max(anchor.x, size.width / 2 + margin),
                    max(bounds.width - size.width / 2 - margin,
                        size.width / 2 + margin))
        // 优先出现在笔尖上方 54pt，上方放不下则改到下方
        var y = anchor.y - size.height / 2 - 54
        if y - size.height / 2 < margin {
            y = anchor.y + size.height / 2 + 54
        }
        y = min(max(y, size.height / 2 + margin),
                max(bounds.height - size.height / 2 - margin,
                    size.height / 2 + margin))
        return CGPoint(x: x, y: y)
    }

    var body: some View {
        ZStack {
            // 透明捕获层：点浮条外收起（原生行为，不压暗画面）
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture { dismiss() }

            paletteBar
                .position(barCenter)
                .scaleEffect(appeared ? 1 : 0.55,
                             anchor: UnitPoint(x: 0.5, y: 1.15))
                .opacity(appeared ? 1 : 0)
                .shadow(color: .black.opacity(0.22), radius: 22, y: 10)
        }
        .onAppear {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.68)) {
                appeared = true
            }
        }
    }

    private var paletteBar: some View {
        Group {
            if useTwoRows {
                VStack(spacing: 6) {
                    ForEach(Array(groupedItems.enumerated()), id: \.offset) { _, group in
                        HStack(spacing: 0) {
                            ForEach(group) { item in toolButton(item) }
                        }
                    }
                }
            } else {
                HStack(spacing: 0) {
                    ForEach(Array(groupedItems.enumerated()), id: \.offset) { groupIndex, group in
                        if groupIndex > 0 {
                            Divider()
                                .frame(height: 34)
                                .padding(.horizontal, 6)
                        }
                        ForEach(group) { item in toolButton(item) }
                    }
                }
            }
        }
        .padding(barPadding)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 26, style: .continuous),
                     interactive: true)
    }

    private func toolButton(_ item: PaletteItem) -> some View {
        let hovered = hoveredID == item.id
        return Button {
            guard item.isEnabled else { return }
            Haptics.alignment()
            item.action()
            dismiss()
        } label: {
            VStack(spacing: 2) {
                Image(systemName: item.icon)
                    .font(.system(size: 19, weight: .semibold))
                Text(item.title)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(width: itemWidth, height: itemHeight)
            .foregroundStyle(item.isSelected ? Color.white : Color.primary)
            .background {
                if item.isSelected {
                    RoundedRectangle(cornerRadius: 17, style: .continuous)
                        .fill(Color.accentColor)
                        .shadow(color: Color.accentColor.opacity(0.45),
                                radius: 8, y: 3)
                } else if hovered && item.isEnabled {
                    RoundedRectangle(cornerRadius: 17, style: .continuous)
                        .fill(Color.primary.opacity(0.10))
                }
            }
            .opacity(item.isEnabled ? 1 : 0.35)
        }
        .buttonStyle(PressableStyle())
        .disabled(!item.isEnabled)
        .scaleEffect(hovered && item.isEnabled ? 1.08 : 1.0)
        .animation(.spring(response: 0.26, dampingFraction: 0.7), value: hovered)
        .onHover { inside in
            // Pencil/指针悬停高亮预览
            hoveredID = inside ? item.id : (hoveredID == item.id ? nil : hoveredID)
        }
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
