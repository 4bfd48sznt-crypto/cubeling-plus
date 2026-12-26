import SwiftUI

/// 主界面：iOS 原生设计语言
/// - 毛玻璃浮动工具栏/面板（.ultraThinMaterial）、大圆角卡片、SF Symbols
/// - 深浅色自适应（系统语义色），配色克制，无花哨渐变
/// - 调色板/滑杆大触控（≥44pt），选中态高亮 + spring 动画
/// - 每个可收起面板都有可见关闭按钮
struct ContentView: View {
    @StateObject private var store = StructureStore()
    @State private var tab: ViewTab = .scene3D
    @State private var isometricRequest = 0
    @State private var showPanel = true
    @State private var showClearConfirm = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground).ignoresSafeArea()

            if sizeClass == .regular {
                HStack(spacing: 0) {
                    mainArea
                    if showPanel {
                        controlPanel
                            .frame(width: 330)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
            } else {
                VStack(spacing: 0) {
                    mainArea
                    if showPanel {
                        controlPanel
                            .frame(maxHeight: 380)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
            }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: showPanel)
        .confirmationDialog("清空全部立方体？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清空", role: .destructive) { store.clearAll() }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: 主区域（视图切换 + 内容）

    private var mainArea: some View {
        VStack(spacing: 12) {
            topBar
            ZStack {
                switch tab {
                case .scene3D:
                    CubeSceneView(store: store, isometricRequest: isometricRequest)
                        .transition(.opacity)
                case .plan:
                    PlanView(store: store)
                        .transition(.opacity)
                case .ortho:
                    OrthographicViews(store: store)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            .animation(.easeInOut(duration: 0.25), value: tab)
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("立方截面")
                    .font(.title3.weight(.bold))
                Text("\(store.blocks.count) 块 · \(store.gridSize)×\(store.gridSize) 底板")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()

            // 视图切换（分段毛玻璃）
            HStack(spacing: 2) {
                ForEach(ViewTab.allCases) { item in
                    Button {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) { tab = item }
                    } label: {
                        Group {
                            if sizeClass == .regular {
                                Label(item.rawValue, systemImage: item.icon)
                                    .labelStyle(.titleAndIcon)
                            } else {
                                Label(item.rawValue, systemImage: item.icon)
                                    .labelStyle(.iconOnly)
                            }
                        }
                        .font(.subheadline.weight(tab == item ? .semibold : .regular))
                            .padding(.horizontal, 10)
                            .frame(minHeight: 40)
                            .background(tab == item ? Color.accentColor.opacity(0.16) : Color.clear,
                                        in: Capsule())
                            .foregroundStyle(tab == item ? Color.accentColor : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))

            if tab == .scene3D {
                toolbarButton(icon: "view.3d", label: "等轴测") {
                    isometricRequest += 1
                }
            }
            toolbarButton(icon: showPanel ? "sidebar.right" : "slider.horizontal.3",
                          label: showPanel ? "收起面板" : "打开面板") {
                showPanel.toggle()
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    private func toolbarButton(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .frame(width: 44, height: 44)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.08)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: 控制面板

    private var controlPanel: some View {
        ScrollView {
            VStack(spacing: 14) {
                HStack {
                    Text("控制面板").font(.headline)
                    Spacer()
                    Button {
                        showPanel = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭面板")
                }

                modeCard
                paletteCard
                sectionCard
                structureCard
            }
            .padding(16)
        }
        .background(.ultraThinMaterial)
    }

    private func card<Content: View>(title: String, icon: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var modeCard: some View {
        card(title: "编辑模式", icon: "hand.tap.fill") {
            HStack(spacing: 8) {
                ForEach(EditMode.allCases) { item in
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                            store.mode = item
                        }
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: item.icon).font(.body)
                            Text(item.rawValue).font(.caption.weight(.medium))
                        }
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(store.mode == item ? Color.accentColor : Color.primary.opacity(0.06),
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(store.mode == item ? Color.white : Color.primary)
                        .scaleEffect(store.mode == item ? 1.03 : 1.0)
                    }
                    .buttonStyle(.plain)
                }
            }
            Text(modeHint)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var modeHint: String {
        switch store.mode {
        case .build: return "点底板或立方体顶面加块，长按删块，单指旋转、双指缩放"
        case .paint: return "点已有立方体，改成当前选中的颜色"
        case .erase: return "点立方体删除它"
        }
    }

    private var paletteCard: some View {
        card(title: "颜色", icon: "paintpalette.fill") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 5), spacing: 10) {
                ForEach(0..<Palette.count, id: \.self) { index in
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.65)) {
                            store.selectedColor = index
                        }
                    } label: {
                        Circle()
                            .fill(Palette.color(index))
                            .frame(height: 48)
                            .overlay {
                                if store.selectedColor == index {
                                    Image(systemName: "checkmark")
                                        .font(.body.weight(.bold))
                                        .foregroundStyle(.white)
                                        .shadow(radius: 2)
                                }
                            }
                            .overlay {
                                Circle().strokeBorder(
                                    store.selectedColor == index ? Color.primary.opacity(0.55) : Color.primary.opacity(0.12),
                                    lineWidth: store.selectedColor == index ? 3 : 1)
                            }
                            .scaleEffect(store.selectedColor == index ? 1.12 : 1.0)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Palette.names[index])
                }
            }
            Toggle(isOn: $store.autoColorByLayer) {
                Label("按层自动配色", systemImage: "square.3.layers.3d")
                    .font(.subheadline)
            }
            .frame(minHeight: 44)
        }
    }

    private var sectionCard: some View {
        card(title: "截面", icon: "scissors") {
            // 轴向选择
            HStack(spacing: 8) {
                ForEach(SectionAxis.allCases) { axis in
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            store.sectionAxis = axis
                        }
                    } label: {
                        Text(axis.rawValue)
                            .font(.subheadline.weight(store.sectionAxis == axis ? .semibold : .regular))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(store.sectionAxis == axis
                                        ? Color(red: 1.0, green: 0.15, blue: 0.65)
                                        : Color.primary.opacity(0.06),
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(store.sectionAxis == axis ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if store.sectionAxis != .none {
                VStack(spacing: 6) {
                    HStack {
                        Text("截面位置")
                            .font(.subheadline)
                        Spacer()
                        Text(String(format: "%.2f", store.sectionPosition))
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                            .foregroundStyle(Color(red: 1.0, green: 0.15, blue: 0.65))
                    }
                    Slider(value: $store.sectionPosition,
                           in: 0...Double(store.sectionLimit),
                           step: 0.25)
                        .tint(Color(red: 1.0, green: 0.15, blue: 0.65))
                        .frame(minHeight: 44)
                    HStack {
                        Text("停在半块处能看到剖面线截面")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("居中") {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                                store.sectionPosition = Double(store.sectionLimit) / 2 + 0.5
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .frame(minWidth: 44, minHeight: 32)
                    }
                }

                Picker("截面另一侧", selection: $store.sectionStyle) {
                    ForEach(SectionStyle.allCases) { style in
                        Text(style.rawValue).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .frame(minHeight: 44)

                Toggle(isOn: $store.onlySectionLayer) {
                    Label("只看截面层", systemImage: "square.3.layers.3d.down.right")
                        .font(.subheadline)
                }
                .frame(minHeight: 44)
            } else {
                Text("选一个轴向，拖动滑杆移动截面，被切到的块会以品红剖面线高亮")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var structureCard: some View {
        card(title: "结构", icon: "building.2.fill") {
            Stepper(value: $store.gridSize, in: 4...10) {
                Label("底板 \(store.gridSize) × \(store.gridSize)", systemImage: "square.grid.3x3")
                    .font(.subheadline)
            }
            .frame(minHeight: 44)

            HStack(spacing: 8) {
                actionButton(icon: "arrow.uturn.backward", title: "撤销", enabled: store.canUndo) {
                    store.undo()
                }
                actionButton(icon: "arrow.uturn.forward", title: "重做", enabled: store.canRedo) {
                    store.redo()
                }
                actionButton(icon: "sparkles", title: "示例", enabled: true) {
                    store.loadExample()
                }
                actionButton(icon: "trash", title: "清空", enabled: !store.blocks.isEmpty) {
                    showClearConfirm = true
                }
            }
        }
    }

    private func actionButton(icon: String, title: String, enabled: Bool,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.body)
                Text(title).font(.caption.weight(.medium))
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Color.primary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.5))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}
