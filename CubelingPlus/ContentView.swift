import SwiftUI
import UIKit

/// 按压缩放的按钮样式（所有可点卡片/按钮统一手感）
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            .opacity(configuration.isPressed ? 0.85 : 1.0)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// 液态玻璃质感：iOS 26+ 用系统 glassEffect（真折射/边缘高光），
/// 低版本回退 ultraThinMaterial + 渐变高光 + 描边近似玻璃。
/// 部署目标保持 iOS 16，glassEffect 以 #available 守卫。
struct LiquidGlass<S: InsettableShape>: ViewModifier {
    var shape: S
    var tint: Color? = nil
    var interactive: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(glass, in: shape)
        } else {
            content
                .background {
                    shape.fill(
                        LinearGradient(
                            colors: [
                                (tint ?? Color.white).opacity(colorScheme == .dark ? 0.16 : 0.30),
                                (tint ?? Color.white).opacity(0.03)
                            ],
                            startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                .background(.ultraThinMaterial, in: shape)
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(colorScheme == .dark ? 0.38 : 0.65),
                                Color.white.opacity(0.08),
                                Color.black.opacity(0.06)
                            ],
                            startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.10), radius: 12, y: 5)
        }
    }

    @available(iOS 26.0, *)
    private var glass: Glass {
        var result = Glass.regular
        if let tint { result = result.tint(tint) }
        if interactive { result = result.interactive() }
        return result
    }
}

extension View {
    /// 液态玻璃背景（面板/工具栏/胶囊/按钮统一入口）
    func liquidGlass<S: InsettableShape>(in shape: S, tint: Color? = nil,
                               interactive: Bool = false) -> some View {
        modifier(LiquidGlass(shape: shape, tint: tint, interactive: interactive))
    }
}

/// Apple Pencil Pro 捏合唤出/收起原生式弧形工具调板
/// （iPadOS 18+，低版本无此手势静默跳过；手指用户可用画布右下按钮）
struct PencilSqueezeCycle: ViewModifier {
    var action: () -> Void
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onPencilSqueeze { phase in
                if case .ended = phase { action() }
            }
        } else {
            content
        }
    }
}

/// 主界面 v2：iPad 右侧面板优先，iPhone 底部面板。
/// 设计：毛玻璃材质、大圆角卡片、克制描边/阴影、SF Symbols、
/// 模式/页签胶囊用 matchedGeometry 滑动、面板与状态变化 spring 过渡。
struct ContentView: View {
    @ObservedObject var store: StructureStore
    @State private var tab: ViewTab = .scene3D
    @State private var isometricRequest = 0
    @State private var sectionCameraRequest = 0
    @State private var showSaveCardSheet = false
    @State private var editingCard: SavedCard?
    @State private var cardNameText = ""
    @State private var cardNoteText = ""
    @State private var pendingOpenCard: SavedCard?
    @State private var pendingDeleteCard: SavedCard?
    @State private var showPanel = true
    @State private var showClearConfirm = false
    @State private var pendingDeleteObjectID: UUID?
    @State private var showRename = false
    @State private var renameText = ""
    @State private var pickerSource: PickerSource?
    @State private var pickedImage: UIImage?
    @State private var showPhotoSheet = false
    @State private var showPencilPalette = false
    /// Pencil 最近悬停点（画布坐标），捏合时弧形调板以此为圆心弹出
    @State private var lastPencilHover: CGPoint?
    /// 调板打开瞬间冻结的锚点（v8 修冲突：v7 锚点绑实时悬停点，
    /// 笔一动浮条跟着跑、工具永远点不中；打开后锚点不再随笔移动）
    @State private var paletteAnchor: CGPoint?
    @Environment(\.horizontalSizeClass) private var sizeClass

    enum PickerSource: Identifiable {
        case camera, library
        var id: String { self == .camera ? "camera" : "library" }
    }

    var body: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground).ignoresSafeArea()
            layout
            if !store.toast.isEmpty {
                ToastView(text: store.toast)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(10)
            }
        }
        .modifier(PencilSqueezeCycle { togglePencilPalette() })
        .onAppear { store.loadCardsIfNeeded() }
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: showPanel)
        .animation(.spring(response: 0.38, dampingFraction: 0.85), value: store.toast)
        .onChange(of: store.toast) { newValue in
            guard !newValue.isEmpty else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) {
                if store.toast == newValue {
                    withAnimation { store.toast = "" }
                }
            }
        }
        .modifier(ContentDialogsModifier(
            store: store, tab: $tab, showClearConfirm: $showClearConfirm,
            pendingDeleteObjectID: $pendingDeleteObjectID,
            showRename: $showRename, renameText: $renameText,
            pendingOpenCard: $pendingOpenCard,
            pendingDeleteCard: $pendingDeleteCard))
        .modifier(ContentSheetsModifier(
            store: store, tab: $tab, pickerSource: $pickerSource,
            pickedImage: $pickedImage, showPhotoSheet: $showPhotoSheet,
            showSaveCardSheet: $showSaveCardSheet, editingCard: $editingCard,
            cardNameText: $cardNameText, cardNoteText: $cardNoteText))
    }

    /// v9.3：顶层分区 AnyView 擦除，避免 ContentView body 泛型类型
    /// 嵌套过深导致首帧 swift_getTypeByMangledName 递归爆栈
    private var layout: AnyView {
        if sizeClass == .regular {
            return AnyView(HStack(spacing: 0) {
                mainAreaView
                if showPanel {
                    controlPanelView
                        .frame(width: 362)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            })
        }
        return AnyView(VStack(spacing: 0) {
            mainAreaView
            if showPanel {
                controlPanelView
                    .frame(maxHeight: 400)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        })
    }

    private var mainAreaView: MainAreaView {
        MainAreaView(store: store, tab: $tab,
                     isometricRequest: $isometricRequest,
                     sectionCameraRequest: $sectionCameraRequest,
                     showPanel: $showPanel,
                     showPencilPalette: $showPencilPalette,
                     paletteAnchor: $paletteAnchor,
                     lastPencilHover: $lastPencilHover,
                     paletteItems: paletteItems,
                     onTogglePalette: { togglePencilPalette() })
    }

    private var controlPanelView: ControlPanelView {
        ControlPanelView(store: store, showPanel: $showPanel, tab: $tab,
                         pendingDeleteObjectID: $pendingDeleteObjectID,
                         renameText: $renameText, showRename: $showRename,
                         pickerSource: $pickerSource,
                         pendingOpenCard: $pendingOpenCard,
                         pendingDeleteCard: $pendingDeleteCard,
                         editingCard: $editingCard,
                         cardNameText: $cardNameText,
                         cardNoteText: $cardNoteText,
                         showSaveCardSheet: $showSaveCardSheet,
                         showClearConfirm: $showClearConfirm,
                         sectionCameraRequest: $sectionCameraRequest)
    }

    private func togglePencilPalette() {
        guard tab == .scene3D, !store.assemblyActive else { return }
        if !showPencilPalette {
            paletteAnchor = lastPencilHover   // 冻结笔尖位置为弧心
        }
        withAnimation(.spring(response: 0.38, dampingFraction: 0.72)) {
            showPencilPalette.toggle()
        }
        if showPencilPalette { Haptics.alignment() }
    }

    /// 切换编辑模式（浮动工具条与面板共用同一逻辑）
    private func selectMode(_ mode: EditMode) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
            if mode == .sectionPick {
                if store.sectionKind.neededPoints == 0 {
                    store.beginSectionPicking(kind: .threePoint)
                } else {
                    store.mode = .sectionPick
                }
            } else {
                store.mode = mode
            }
        }
    }

    /// 弧形调板的工具清单（数据驱动，拓展只在此加一项，
    /// 最近 3 个优先显示、展开沿弧排布见 PencilPalette.swift）
    private var paletteItems: [PaletteItem] {
        var items: [PaletteItem] = EditMode.allCases.map { mode in
            PaletteItem(id: "mode-\(mode.rawValue)", title: mode.rawValue,
                        icon: mode.icon, group: .mode,
                        isSelected: store.mode == mode) {
                selectMode(mode)
            }
        }
        items += [
            PaletteItem(id: "undo", title: "撤销", icon: "arrow.uturn.backward",
                        group: .action, isEnabled: store.canUndo) {
                store.undo()
            },
            PaletteItem(id: "redo", title: "重做", icon: "arrow.uturn.forward",
                        group: .action, isEnabled: store.canRedo) {
                store.redo()
            },
            PaletteItem(id: "face-section", title: "正对截面",
                        icon: "rectangle.on.rectangle.angled", group: .action,
                        isEnabled: store.currentPlane != nil) {
                sectionCameraRequest += 1
            },
            PaletteItem(id: "clear-section", title: "清截面",
                        icon: "xmark.circle", group: .action,
                        isEnabled: store.sectionKind != .off) {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    store.clearSection()
                }
            },
            PaletteItem(id: "save-card", title: "存题卡",
                        icon: "plus.rectangle.on.rectangle.fill", group: .action) {
                cardNameText = "题卡\(store.cards.count + 1)"
                cardNoteText = ""
                showSaveCardSheet = true
            }
        ]
        return items
    }

    /// 题卡保存/改名表单（有明确取消/保存，防误触）
}


// MARK: - v9.3 拆分：弹窗/表单修饰符独立结构体（降 body 类型嵌套深度）

struct ContentDialogsModifier: ViewModifier {
    @ObservedObject var store: StructureStore
    @Binding var tab: ViewTab
    @Binding var showClearConfirm: Bool
    @Binding var pendingDeleteObjectID: UUID?
    @Binding var showRename: Bool
    @Binding var renameText: String
    @Binding var pendingOpenCard: SavedCard?
    @Binding var pendingDeleteCard: SavedCard?

    func body(content: Content) -> some View {
        content
        .confirmationDialog("清空全部对象？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清空", role: .destructive) { store.clearAll() }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("删除这个对象？",
                            isPresented: Binding(get: { pendingDeleteObjectID != nil },
                                                 set: { if !$0 { pendingDeleteObjectID = nil } }),
                            titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let id = pendingDeleteObjectID { store.deleteObject(id: id) }
                pendingDeleteObjectID = nil
            }
            Button("取消", role: .cancel) { pendingDeleteObjectID = nil }
        }
        .alert("重命名对象", isPresented: $showRename) {
            TextField("名称", text: $renameText)
            Button("保存") {
                if let id = store.selectedObjectID {
                    store.renameObject(id: id, name: renameText)
                }
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("打开题卡「\(pendingOpenCard?.name ?? "")」？将替换当前立体（可撤销）",
                            isPresented: Binding(get: { pendingOpenCard != nil },
                                                 set: { if !$0 { pendingOpenCard = nil } }),
                            titleVisibility: .visible) {
            Button("打开") {
                if let savedCard = pendingOpenCard {
                    tab = .scene3D
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                        store.openCard(savedCard)
                    }
                    Haptics.success()
                }
                pendingOpenCard = nil
            }
            Button("取消", role: .cancel) { pendingOpenCard = nil }
        }
        .confirmationDialog("删除题卡「\(pendingDeleteCard?.name ?? "")」？",
                            isPresented: Binding(get: { pendingDeleteCard != nil },
                                                 set: { if !$0 { pendingDeleteCard = nil } }),
                            titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let savedCard = pendingDeleteCard {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                        store.deleteCard(id: savedCard.id)
                    }
                }
                pendingDeleteCard = nil
            }
            Button("取消", role: .cancel) { pendingDeleteCard = nil }
        }
    }
}

struct ContentSheetsModifier: ViewModifier {
    @ObservedObject var store: StructureStore
    @Binding var tab: ViewTab
    @Binding var pickerSource: ContentView.PickerSource?
    @Binding var pickedImage: UIImage?
    @Binding var showPhotoSheet: Bool
    @Binding var showSaveCardSheet: Bool
    @Binding var editingCard: SavedCard?
    @Binding var cardNameText: String
    @Binding var cardNoteText: String

    func body(content: Content) -> some View {
        content
        .sheet(item: $pickerSource) { source in
            ImagePicker(source: source == .camera ? .camera : .photoLibrary) { image in
                if let image {
                    pickedImage = image
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        showPhotoSheet = true
                    }
                }
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showPhotoSheet) {
            if let pickedImage {
                PhotoGenerateSheet(store: store, image: pickedImage)
            }
        }
        .sheet(isPresented: $showSaveCardSheet) {
            CardEditSheetView(title: "保存题卡", saveTitle: "保存", cardNameText: $cardNameText, cardNoteText: $cardNoteText, onDismiss: { showSaveCardSheet = false; editingCard = nil }) {
                tab = .scene3D
                store.beginSaveCard(name: cardNameText, note: cardNoteText)
            }
        }
        .sheet(item: $editingCard) { savedCard in
            CardEditSheetView(title: "改名/备注", saveTitle: "保存修改", cardNameText: $cardNameText, cardNoteText: $cardNoteText, onDismiss: { showSaveCardSheet = false; editingCard = nil }) {
                store.renameCard(id: savedCard.id, name: cardNameText, note: cardNoteText)
            }
        }
    }
}

struct ToastView: View {
    let text: String
    var body: some View {
        VStack {
            Spacer()
            Text(text)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .liquidGlass(in: Capsule())
                .padding(.horizontal, 24)
                .padding(.bottom, 26)
        }
    }
}

/// 面板卡片容器（AnyView 擦除内容类型，切断泛型嵌套链）
struct PanelCard: View {
    let title: String
    let icon: String
    let content: AnyView

    init(title: String, icon: String,
         @ViewBuilder content: () -> some View) {
        self.title = title
        self.icon = icon
        self.content = AnyView(content())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

struct SmallButtonView: View {
    let icon: String
    let title: String
    var tint: Color = .primary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.body.weight(.medium))
                Text(title).font(.caption.weight(.medium))
            }
            .frame(maxWidth: .infinity, minHeight: 54)
            .liquidGlass(in: RoundedRectangle(cornerRadius: 15, style: .continuous),
                         interactive: true)
            .foregroundStyle(tint)
        }
        .buttonStyle(PressableStyle())
    }
}


/// 题卡保存/改名表单（有明确取消/保存，防误触）
struct CardEditSheetView: View {
    let title: String
    let saveTitle: String
    @Binding var cardNameText: String
    @Binding var cardNoteText: String
    let onDismiss: () -> Void
    let onSave: () -> Void

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("题卡名称").font(.subheadline.weight(.semibold))
                        TextField("如：2024国考截面题", text: $cardNameText)
                            .textFieldStyle(.roundedBorder)
                            .frame(minHeight: 48)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("来源/备注（可选）").font(.subheadline.weight(.semibold))
                        TextField("如：粉笔模考第3题，截面为六边形", text: $cardNoteText)
                            .textFieldStyle(.roundedBorder)
                            .frame(minHeight: 48)
                    }
                    Text("保存内容：全部对象（含曲面体）、截面状态与当前相机视角。打开题卡时一并恢复。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        onSave()
                        showSaveCardSheet = false
                        editingCard = nil
                    } label: {
                        Label(saveTitle, systemImage: "checkmark.circle.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 54)
                    }
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                    .foregroundStyle(.white)
                    .buttonStyle(PressableStyle())
                    .disabled(cardNameText.trimmingCharacters(in: .whitespaces).isEmpty)
                    .opacity(cardNameText.trimmingCharacters(in: .whitespaces).isEmpty ? 0.45 : 1)
                }
                .padding(20)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        showSaveCardSheet = false
                        editingCard = nil
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}


// MARK: - v9.3 拆分：主区域独立结构体

struct MainAreaView: View {
    @ObservedObject var store: StructureStore
    @Binding var tab: ViewTab
    @Binding var isometricRequest: Int
    @Binding var sectionCameraRequest: Int
    @Binding var showPanel: Bool
    @Binding var showPencilPalette: Bool
    @Binding var paletteAnchor: CGPoint?
    @Binding var lastPencilHover: CGPoint?
    let paletteItems: [PaletteItem]
    let onTogglePalette: () -> Void

    var body: some View {
        VStack(spacing: 12) {
                TopBarView(store: store, tab: $tab, isometricRequest: $isometricRequest, sectionCameraRequest: $sectionCameraRequest, showPanel: $showPanel)
            ZStack(alignment: .topLeading) {
                Group {
                    switch tab {
                    case .scene3D:
                        CubeSceneView(store: store, isometricRequest: isometricRequest,
                                      sectionCameraRequest: sectionCameraRequest)
                    case .plan:
                        PlanView(store: store)
                    case .ortho:
                        OrthographicViews(store: store)
                    }
                }
                .transition(.opacity)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // 调板打开时画布不接事件：CubeSCNView 触摸/相机手势
                // 不再与调板按钮抢 Pencil 点按（v8 修冲突）
                .allowsHitTesting(!showPencilPalette)

                if tab == .scene3D {
                        StatusPillView(store: store)
                        .padding(14)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if tab == .scene3D, !store.sectionDragReadout.isEmpty {
                    VStack {
                        Text(store.sectionDragReadout)
                            .font(.headline.monospacedDigit())
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .liquidGlass(in: Capsule())
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 14)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    .allowsHitTesting(false)
                }

                // 手指用户手动唤出弧形调板（右下角，不挡模型主体；
                // 左撇子左手握笔时右下为非持笔侧）
                if tab == .scene3D, !showPencilPalette {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Button { onTogglePalette() } label: {
                                Image(systemName: "pencil.and.scribble")
                                    .font(.body.weight(.semibold))
                                    .frame(width: 48, height: 48)
                                    .liquidGlass(in: Circle(), interactive: true)
                            }
                            .buttonStyle(PressableStyle())
                            .accessibilityLabel("打开工具调板")
                        }
                    }
                    .padding(14)
                    .transition(.scale.combined(with: .opacity))
                }

                // 原生式弧形工具调板：以捏合瞬间笔尖为弧心（冻结锚点），
                // 无位置时画布中下部居中，弧朝上展开
                if tab == .scene3D, showPencilPalette {
                    GeometryReader { geo in
                        PencilPaletteView(
                            items: paletteItems,
                            anchor: paletteAnchor
                                ?? CGPoint(x: geo.size.width / 2,
                                           y: geo.size.height * 0.68),
                            bounds: geo.size
                        ) {
                            withAnimation(.spring(response: 0.3,
                                                  dampingFraction: 0.84)) {
                                showPencilPalette = false
                            }
                        }
                    }
                    .transition(.opacity)
                    .zIndex(5)
                }
            }
            .onContinuousHover { phase in
                // 记录 Pencil/指针悬停点，捏合时弧形调板以笔尖为弧心；
                // 调板打开期间不更新，避免锚点随笔漂移（v8 修冲突）
                if !showPencilPalette, case .active(let location) = phase {
                    lastPencilHover = location
                }
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06)))
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .shadow(color: .black.opacity(0.06), radius: 18, y: 8)
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            .animation(.easeInOut(duration: 0.28), value: tab)
        }
    }
}


/// 当前模式/截面进度状态条，一目了然防误触
struct StatusPillView: View {
    @ObservedObject var store: StructureStore

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: store.mode.icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(store.mode == .view ? Color.accentColor : Color.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(statusTitle)
                    .font(.subheadline.weight(.semibold))
                Text(statusHint)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if store.sectionKind.neededPoints > 0 {
                HStack(spacing: 5) {
                    ForEach(0..<store.sectionKind.neededPoints, id: \.self) { i in
                        Circle()
                            .fill(i < store.pickedPoints.count
                                  ? Color(red: 1, green: 0.15, blue: 0.65)
                                  : Color.secondary.opacity(0.3))
                            .frame(width: 10, height: 10)
                            .scaleEffect(i < store.pickedPoints.count ? 1.15 : 1.0)
                    }
                }
                .animation(.spring(response: 0.3, dampingFraction: 0.6),
                           value: store.pickedPoints.count)
            }
            if store.sectionKind != .off {
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        store.clearSection()
                    }
                    Haptics.tap()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color(red: 1, green: 0.32, blue: 0.05))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("清除截面")
                .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .frame(maxWidth: 430, alignment: .leading)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: store.mode)
    }

    /// 空对象选中时状态条明确提示第一块落点由用户点选
    private var statusHint: String {
        if store.mode == .add, let object = store.selectedObject, object.isEmpty {
            return "「\(object.name)」是空对象：点底板或已有物体表面，你点的位置就是第一块"
        }
        return store.mode.hint
    }

    private var statusTitle: String {
        if store.mode == .sectionPick {
            return "\(store.sectionKind.rawValue) · 已选 \(store.pickedPoints.count)/\(store.sectionKind.neededPoints) 点"
        }
        if store.currentPlane != nil {
            return "\(store.mode.rawValue)模式 · 截面生效中"
        }
        if let object = store.selectedObject {
            let emptyText = object.isEmpty ? "（空对象）" : ""
            return "\(store.mode.rawValue)模式 · \(object.name)\(emptyText)\(object.locked ? "（已锁定）" : "")"
        }
        return "\(store.mode.rawValue)模式"
    }
}


struct TopBarView: View {
    @ObservedObject var store: StructureStore
    @Binding var tab: ViewTab
    @Binding var isometricRequest: Int
    @Binding var sectionCameraRequest: Int
    @Binding var showPanel: Bool
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Namespace private var pillNamespace

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("立方截面")
                    .font(.title3.weight(.bold))
                Text("\(store.objects.count) 个对象 · \(store.totalBlocks) 块")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()

            HStack(spacing: 2) {
                ForEach(ViewTab.allCases) { item in
                    Button {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { tab = item }
                    } label: {
                        Group {
                            if sizeClass == .regular {
                                Label(item.rawValue, systemImage: item.icon)
                            } else {
                                Label(item.rawValue, systemImage: item.icon).labelStyle(.iconOnly)
                            }
                        }
                        .font(.subheadline.weight(tab == item ? .semibold : .regular))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 40)
                        .background {
                            if tab == item {
                                Capsule()
                                    .fill(Color.accentColor.opacity(0.16))
                                    .matchedGeometryEffect(id: "tabPill", in: pillNamespace)
                            }
                        }
                        .foregroundStyle(tab == item ? Color.accentColor : Color.primary)
                    }
                    .buttonStyle(PressableStyle())
                }
            }
            .padding(3)
            .liquidGlass(in: Capsule(), interactive: true)

            if tab == .scene3D {
                if store.currentPlane != nil {
                    toolbarButton(icon: "rectangle.on.rectangle.angled", label: "正对截面视角") {
                        sectionCameraRequest += 1
                    }
                    .transition(.scale.combined(with: .opacity))
                }
                toolbarButton(icon: "view.3d", label: "等轴测视角") {
                    isometricRequest += 1
                }
            }
            toolbarButton(icon: showPanel ? "sidebar.right" : "slider.horizontal.3",
                          label: showPanel ? "收起面板" : "打开面板") {
                withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) {
                    showPanel.toggle()
                }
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
                .liquidGlass(in: Circle(), interactive: true)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
    }
}


// MARK: - v9.3 拆分：控制面板独立结构体，只组合各卡片结构体

struct ControlPanelView: View {
    @ObservedObject var store: StructureStore
    @Binding var showPanel: Bool
    @Binding var tab: ViewTab
    @Binding var pendingDeleteObjectID: UUID?
    @Binding var renameText: String
    @Binding var showRename: Bool
    @Binding var pickerSource: ContentView.PickerSource?
    @Binding var pendingOpenCard: SavedCard?
    @Binding var pendingDeleteCard: SavedCard?
    @Binding var editingCard: SavedCard?
    @Binding var cardNameText: String
    @Binding var cardNoteText: String
    @Binding var showSaveCardSheet: Bool
    @Binding var showClearConfirm: Bool
    @Binding var sectionCameraRequest: Int

    var body: some View {
        ScrollView {
            // v9.1：懒加载面板卡片，首帧只构建可见部分，
            // 避免 iPad 启动时全卡片+SceneKit 同步叠加触发看门狗
            LazyVStack(spacing: 14) {
                HStack {
                    Text("控制面板").font(.headline)
                    Spacer()
                    Button {
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) {
                            showPanel = false
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel("关闭面板")
                }

                if store.assemblyActive {
                    AssemblyCardView(store: store)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    Text("演示期间编辑已暂停（防误触），可旋转/缩放相机观看；退出演示后恢复编辑与截面显示。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ModeCardView(store: store)
                    ObjectsCardView(store: store, pendingDeleteObjectID: $pendingDeleteObjectID, renameText: $renameText, showRename: $showRename)
                    AssemblyEntryCardView(store: store, tab: $tab)
                if store.selectedObject != nil {
                        TransformCardView(store: store)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if store.selectedObject?.isCurved == true {
                        CurvedParamCardView(store: store)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                    SectionCardView(store: store, sectionCameraRequest: $sectionCameraRequest)
                    PaletteCardView(store: store)
                    CurvedLibraryCardView(store: store)
                    LibraryCardView(store: store)
                    PhotoCardView(store: store, pickerSource: $pickerSource)
                    CardsCardView(store: store, cardNameText: $cardNameText, cardNoteText: $cardNoteText, showSaveCardSheet: $showSaveCardSheet, pendingOpenCard: $pendingOpenCard, pendingDeleteCard: $pendingDeleteCard, editingCard: $editingCard)
                    StructureCardView(store: store, showClearConfirm: $showClearConfirm)
                }
            }
            .padding(16)
            .animation(.spring(response: 0.4, dampingFraction: 0.88), value: store.objects.count)
            .animation(.spring(response: 0.4, dampingFraction: 0.88), value: store.selectedObjectID)
        }
        .scrollIndicators(.hidden)
        // 内容严格裁剪在面板内，上下渐变过渡，滚动不再穿模叠层
        .mask {
            LinearGradient(
                gradient: Gradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.035),
                    .init(color: .black, location: 0.965),
                    .init(color: .clear, location: 1)
                ]),
                startPoint: .top, endPoint: .bottom)
        }
        .clipShape(Rectangle())
        .liquidGlass(in: Rectangle())
    }
}


struct ModeCardView: View {
    @ObservedObject var store: StructureStore
    @Namespace private var pillNamespace

    var body: some View {
        PanelCard(title: "模式（默认查看，不会误改）", icon: "hand.tap.fill") {
            HStack(spacing: 6) {
                ForEach(EditMode.allCases) { item in
                    Button {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                            if item == .sectionPick {
                                if store.sectionKind.neededPoints == 0 {
                                    store.beginSectionPicking(kind: .threePoint)
                                } else {
                                    store.mode = .sectionPick
                                }
                            } else {
                                store.mode = item
                            }
                        }
                        Haptics.tap()
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: item.icon).font(.body.weight(.medium))
                            Text(item.rawValue).font(.caption2.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .background {
                            if store.mode == item {
                                RoundedRectangle(cornerRadius: 15, style: .continuous)
                                    .fill(item == .view ? Color.accentColor : Color.orange)
                                    .matchedGeometryEffect(id: "modePill", in: pillNamespace)
                                    .shadow(color: (item == .view ? Color.accentColor : Color.orange)
                                        .opacity(0.35), radius: 8, y: 4)
                            } else {
                                RoundedRectangle(cornerRadius: 15, style: .continuous)
                                    .fill(Color.white.opacity(0.10))
                                    .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
                            }
                        }
                        .foregroundStyle(store.mode == item ? Color.white : Color.primary)
                    }
                    .buttonStyle(PressableStyle())
                }
            }
            Text(store.mode.hint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .animation(.easeInOut(duration: 0.2), value: store.mode)
        }
    }
}


struct ObjectsCardView: View {
    @ObservedObject var store: StructureStore
    @Binding var pendingDeleteObjectID: UUID?
    @Binding var renameText: String
    @Binding var showRename: Bool

    var body: some View {
        PanelCard(title: "多面体对象（立体拼合）", icon: "square.stack.3d.up.fill") {
            if store.objects.isEmpty {
                Text("还没有对象，点下面新建，或从图形库载入")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(store.objects) { object in
                ObjectRowView(store: store, object: object, pendingDeleteObjectID: $pendingDeleteObjectID, renameText: $renameText, showRename: $showRename)
            }
            if store.overlapPairCount > 0 {
                Label("有 \(store.overlapPairCount) 处物体重叠（包围体估算），拼合时留意",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
                    .transition(.opacity)
            }
            Button {
                withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                    store.addObject()
                }
            } label: {
                Label("新建空对象", systemImage: "plus.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Color.accentColor,
                                in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .foregroundStyle(.white)
            }
            .buttonStyle(PressableStyle())
            Text("新建的是空对象，不会自动在固定位置生成方块；点底板或已有物体表面，你点的位置就是它的第一块。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}


struct ObjectRowView: View {
    @ObservedObject var store: StructureStore
    let object: PolyObject
    @Binding var pendingDeleteObjectID: UUID?
    @Binding var renameText: String
    @Binding var showRename: Bool

    var body: some View {
        let isSelected = object.id == store.selectedObjectID
        return HStack(spacing: 10) {
            Circle()
                .fill(Palette.color(object.colorIndex))
                .frame(width: 18, height: 18)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.15)))
            VStack(alignment: .leading, spacing: 1) {
                Text(object.name)
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                Text(objectSubtitle(object))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                    store.setLocked(id: object.id, locked: !object.locked)
                }
                Haptics.tap()
            } label: {
                Image(systemName: object.locked ? "lock.fill" : "lock.open.fill")
                    .font(.body.weight(.medium))
                    .frame(width: 44, height: 44)
                    .background(object.locked ? Color.orange.opacity(0.18) : Color.primary.opacity(0.06),
                                in: Circle())
                    .foregroundStyle(object.locked ? Color.orange : Color.secondary)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(object.locked ? "解锁" : "锁定")

            Menu {
                Button {
                    store.selectObject(id: object.id)
                    renameText = object.name
                    showRename = true
                } label: { Label("重命名", systemImage: "pencil") }
                Button {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                        store.duplicateObject(id: object.id)
                    }
                } label: { Label("复制一份", systemImage: "doc.on.doc") }
                Button {
                    store.paintWholeObject(id: object.id)
                } label: { Label("整对象换当前色", systemImage: "paintpalette") }
                Button(role: .destructive) {
                    pendingDeleteObjectID = object.id
                } label: { Label("删除对象", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.body)
                    .frame(width: 44, height: 44)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(isSelected ? Color.accentColor.opacity(0.55) : Color.clear,
                          lineWidth: 1.5))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onTapGesture {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                store.selectObject(id: object.id)
            }
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private func objectSubtitle(_ object: PolyObject) -> String {
        let lockText = object.locked ? " · 已锁定" : ""
        if let spec = object.curved {
            return "\(spec.kind.rawValue) · \(spec.dimensionText)\(lockText)"
        }
        if object.isEmpty {
            return "空对象 · 待放第一块（点底板/物体表面）\(lockText)"
        }
        return "\(object.blocks.count) 块\(lockText)"
    }
}


struct CurvedLibraryCardView: View {
    @ObservedObject var store: StructureStore

    var body: some View {
        PanelCard(title: "曲面几何体（截面题）", icon: "cylinder.fill") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(CurvedKind.allCases) { kind in
                    Button {
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                            store.addCurvedObject(kind: kind)
                        }
                        Haptics.success()
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: kind.icon)
                                .font(.title3)
                                .foregroundStyle(Palette.color(store.selectedColor))
                            Text(kind.rawValue)
                                .font(.caption.weight(.semibold))
                            Text(kind.note)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: 76)
                        .background(Color.primary.opacity(0.05),
                                    in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                        .foregroundStyle(.primary)
                    }
                    .buttonStyle(PressableStyle())
                }
            }
            Text("圆柱/球/圆台/圆环/空心管道与方块对象同级：可锁定、旋转翻转平移拼合、改色；自由截面同样生效，截面橙红填充。空心管道为真实空心，可见内壁。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}


struct CurvedParamCardView: View {
    @ObservedObject var store: StructureStore

    var body: some View {
        PanelCard(title: "曲面体尺寸", icon: "ruler.fill") {
            if let object = store.selectedObject, let spec = object.curved {
                if object.locked {
                    Label("已锁定，先解锁再调尺寸", systemImage: "lock.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                }
                switch spec.kind {
                case .cylinder:
                    CurvedSliderRow(store: store, object: object, title: "半径", keyPath: \.radius, range: 0.5...3)
                    CurvedSliderRow(store: store, object: object, title: "高度", keyPath: \.height, range: 0.8...6)
                case .sphere:
                    CurvedSliderRow(store: store, object: object, title: "半径", keyPath: \.radius, range: 0.5...3)
                case .frustum:
                    CurvedSliderRow(store: store, object: object, title: "下底半径", keyPath: \.radius, range: 0.5...3)
                    CurvedSliderRow(store: store, object: object, title: "上底半径", keyPath: \.secondaryRadius, range: 0.2...3)
                    CurvedSliderRow(store: store, object: object, title: "高度", keyPath: \.height, range: 0.8...6)
                case .torus:
                    CurvedSliderRow(store: store, object: object, title: "环半径", keyPath: \.radius, range: 0.8...2.8)
                    CurvedSliderRow(store: store, object: object, title: "管半径", keyPath: \.secondaryRadius, range: 0.25...1.2)
                case .pipe:
                    CurvedSliderRow(store: store, object: object, title: "外半径", keyPath: \.radius, range: 0.6...2.8)
                    CurvedSliderRow(store: store, object: object, title: "内半径", keyPath: \.secondaryRadius, range: 0.25...2.4)
                    CurvedSliderRow(store: store, object: object, title: "管长", keyPath: \.height, range: 0.8...6)
                }
                Text("当前：\(spec.dimensionText)。调尺寸实时生效，可撤销。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}


struct CurvedSliderRow: View {
    @ObservedObject var store: StructureStore
    let object: PolyObject
    let title: String
    let keyPath: WritableKeyPath<CurvedSpec, Double>
    let range: ClosedRange<Double>

    var body: some View {
        let binding = Binding<Double>(
            get: { store.object(id: object.id)?.curved?[keyPath: keyPath] ?? range.lowerBound },
            set: { newValue in
                guard let current = store.object(id: object.id)?.curved else { return }
                var spec = current
                spec[keyPath: keyPath] = newValue
                store.updateCurvedSpec(id: object.id, spec: spec)
            })
        return VStack(spacing: 2) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text(String(format: "%.2f", binding.wrappedValue))
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }
            Slider(value: binding, in: range, step: 0.05) { editing in
                if editing {
                    store.beginUndoableEdit()
                    store.beginContinuousDrag()
                } else {
                    store.endContinuousDrag()
                }
            }
            .frame(minHeight: 40)
            .disabled(object.locked)
            .opacity(object.locked ? 0.45 : 1)
        }
    }
}


struct TransformCardView: View {
    @ObservedObject var store: StructureStore

    var body: some View {
        PanelCard(title: "选中对象变换（锁定也可拼合）", icon: "rotate.3d") {
            if let object = store.selectedObject {
                if object.isEmpty {
                    Label("空对象：先在「添加」模式点底板或已有物体表面放第一块，再旋转/翻转/平移拼合",
                          systemImage: "hand.tap.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                }
                Text("90° 旋转")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    SmallButtonView(icon: "arrow.triangle.2.circlepath", title: "绕 X 轴") {
                        store.rotate90(objectID: object.id, axis: 0); Haptics.tap()
                    }
                    SmallButtonView(icon: "arrow.triangle.2.circlepath", title: "绕 Y 轴") {
                        store.rotate90(objectID: object.id, axis: 1); Haptics.tap()
                    }
                    SmallButtonView(icon: "arrow.triangle.2.circlepath", title: "绕 Z 轴") {
                        store.rotate90(objectID: object.id, axis: 2); Haptics.tap()
                    }
                }
                Text("镜像翻转")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    SmallButtonView(icon: "arrow.left.and.right", title: "左右翻") {
                        store.flip(objectID: object.id, axis: 0); Haptics.tap()
                    }
                    SmallButtonView(icon: "arrow.up.and.down", title: "上下翻") {
                        store.flip(objectID: object.id, axis: 1); Haptics.tap()
                    }
                    SmallButtonView(icon: "arrow.forward.and.backward", title: "前后翻") {
                        store.flip(objectID: object.id, axis: 2); Haptics.tap()
                    }
                }
                Text("平移（每步 1 格）")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    SmallButtonView(icon: "arrow.left", title: "左") {
                        store.translate(objectID: object.id, delta: Vec3(-1, 0, 0)); Haptics.tap()
                    }
                    SmallButtonView(icon: "arrow.right", title: "右") {
                        store.translate(objectID: object.id, delta: Vec3(1, 0, 0)); Haptics.tap()
                    }
                    SmallButtonView(icon: "arrow.up", title: "升") {
                        store.translate(objectID: object.id, delta: Vec3(0, 1, 0)); Haptics.tap()
                    }
                    SmallButtonView(icon: "arrow.down", title: "降") {
                        store.translate(objectID: object.id, delta: Vec3(0, -1, 0)); Haptics.tap()
                    }
                    SmallButtonView(icon: "arrow.up.left", title: "后") {
                        store.translate(objectID: object.id, delta: Vec3(0, 0, -1)); Haptics.tap()
                    }
                    SmallButtonView(icon: "arrow.down.right", title: "前") {
                        store.translate(objectID: object.id, delta: Vec3(0, 0, 1)); Haptics.tap()
                    }
                }
                Text("任意角度姿态（绕质心）")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                EulerSliderRow(store: store, object: object, axis: 0, label: "X")
                EulerSliderRow(store: store, object: object, axis: 1, label: "Y")
                EulerSliderRow(store: store, object: object, axis: 2, label: "Z")
                Button {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                        store.resetTransform(objectID: object.id)
                    }
                } label: {
                    Label("重置平移与姿态", systemImage: "arrow.counterclockwise")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 40)
                }
                .buttonStyle(PressableStyle())
            }
        }
    }
}


struct EulerSliderRow: View {
    @ObservedObject var store: StructureStore
    let object: PolyObject
    let axis: Int
    let label: String

    var body: some View {
        let binding = Binding<Double>(
            get: {
                guard let current = store.object(id: object.id) else { return 0 }
                switch axis {
                case 0: return current.euler.x
                case 1: return current.euler.y
                default: return current.euler.z
                }
            },
            set: { newValue in
                guard let current = store.object(id: object.id) else { return }
                var euler = current.euler
                switch axis {
                case 0: euler.x = newValue
                case 1: euler.y = newValue
                default: euler.z = newValue
                }
                store.setEuler(objectID: object.id, euler: euler)
            })
        return HStack(spacing: 10) {
            Text(label)
                .font(.caption.weight(.bold))
                .frame(width: 16)
            Slider(value: binding, in: -180...180, step: 1) { editing in
                if editing { store.beginContinuousDrag() } else { store.endContinuousDrag() }
            }
            .frame(minHeight: 36)
            Text("\(Int(binding.wrappedValue))°")
                .font(.caption.monospacedDigit())
                .frame(width: 44, alignment: .trailing)
        }
    }
}


struct SectionCardView: View {
    @ObservedObject var store: StructureStore
    @Binding var sectionCameraRequest: Int

    var body: some View {
        PanelCard(title: "自由截面", icon: "scissors") {
            HStack(spacing: 6) {
                ForEach(SectionKind.allCases) { kind in
                    Button {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                            switch kind {
                            case .off:
                                store.clearSection()
                            case .threePoint, .twoPoint:
                                store.beginSectionPicking(kind: kind)
                            case .axis:
                                store.sectionKind = .axis
                                store.sectionOffset = 0
                                if store.mode == .sectionPick { store.mode = .view }
                            }
                        }
                        Haptics.tap()
                    } label: {
                        Text(kind.rawValue)
                            .font(.caption.weight(store.sectionKind == kind ? .bold : .medium))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(store.sectionKind == kind
                                        ? Color(red: 1, green: 0.32, blue: 0.05)
                                        : Color.primary.opacity(0.06),
                                        in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                            .foregroundStyle(store.sectionKind == kind ? Color.white : Color.primary)
                    }
                    .buttonStyle(PressableStyle())
                }
            }

            switch store.sectionKind {
            case .off:
                Text("三点定面：点 3 个顶点/面心任意斜截；两点定面：点 2 点后转角+平行移动找截面。后方实体保留，挡截面的物体只留框架，截面橙红填充；对方块与曲面体（圆柱/球/圆台/圆环/管道）都生效。删除物体时截面点同步清除。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .threePoint, .twoPoint:
                HStack(spacing: 8) {
                    Label("已选 \(store.pickedPoints.count)/\(store.sectionKind.neededPoints) 点",
                          systemImage: "mappin.and.ellipse")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(red: 1, green: 0.15, blue: 0.65))
                    Spacer()
                    Button("撤销一点") { store.undoLastPick() }
                        .font(.caption.weight(.semibold))
                        .frame(minHeight: 36)
                        .disabled(store.pickedPoints.isEmpty)
                    Button("重新选点") {
                        store.beginSectionPicking(kind: store.sectionKind)
                    }
                    .font(.caption.weight(.semibold))
                    .frame(minHeight: 36)
                }
                if store.threePointsCollinear {
                    Label("三点共线，定不出平面，请撤销一点重选",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                }
                if store.sectionKind == .twoPoint {
                    SectionSliderRow(store: store, title: "绕两点连线转角",
                              value: $store.sectionAngle, range: 0...180, step: 1,
                              format: "%.0f°", hapticTick: 15)
                }
                if store.sectionKind == .threePoint, store.pickedPoints.count >= 3 {
                    SectionSliderRow(store: store, title: "拖圆球绕另两点旋转",
                              value: $store.sectionRotation, range: -180...180, step: 1,
                              format: "%.0f°", hapticTick: 15)
                    Text("也可直接在模型上拖粉色圆球旋转截面、拖橙色箭头平移（单击箭头翻转保留侧）；手柄停手 2.5 秒自动收起，触碰或 Pencil 悬停唤醒。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                SectionSliderRow(store: store, title: "截面平行移动",
                          value: $store.sectionOffset, range: -6...6, step: 0.05,
                          format: "%+.2f", hapticTick: 0.5)
                SectionCommonControlsView(store: store, sectionCameraRequest: $sectionCameraRequest)
            case .axis:
                Picker("平面方向", selection: $store.axisChoice) {
                    Text("X 平面").tag(0)
                    Text("Y 平面").tag(1)
                    Text("Z 平面").tag(2)
                }
                .pickerStyle(.segmented)
                .frame(minHeight: 44)
                SectionSliderRow(store: store, title: "平面位置",
                          value: $store.axisPosition,
                          range: 0...Double(max(store.gridSize, 10)), step: 0.25,
                          format: "%.2f", hapticTick: 0.5)
                SectionSliderRow(store: store, title: "截面平行移动（拖箭头同步）",
                          value: $store.sectionOffset, range: -6...6, step: 0.05,
                          format: "%+.2f", hapticTick: 0.5)
                SectionCommonControlsView(store: store, sectionCameraRequest: $sectionCameraRequest)
            }
        }
    }
}


struct SectionCommonControlsView: View {
    @ObservedObject var store: StructureStore
    @Binding var sectionCameraRequest: Int

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        store.flipSide.toggle()
                    }
                    Haptics.tap()
                } label: {
                    Label("翻转保留侧", systemImage: "arrow.left.arrow.right")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(store.flipSide
                                    ? Color(red: 1, green: 0.32, blue: 0.05).opacity(0.16)
                                    : Color.primary.opacity(0.06),
                                    in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .foregroundStyle(store.flipSide
                                         ? Color(red: 1, green: 0.32, blue: 0.05)
                                         : Color.primary)
                }
                .buttonStyle(PressableStyle())

                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        store.clearSection()
                    }
                } label: {
                    Label("清除截面", systemImage: "xmark.circle")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color.primary.opacity(0.06),
                                    in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .foregroundStyle(.primary)
                }
                .buttonStyle(PressableStyle())
            }
            Button {
                sectionCameraRequest += 1
            } label: {
                Label("正对截面看真实形状", systemImage: "rectangle.on.rectangle.angled")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(Color.accentColor.opacity(0.14),
                                in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(PressableStyle())
            .disabled(store.currentPlane == nil)
            .opacity(store.currentPlane == nil ? 0.45 : 1)
            Toggle(isOn: $store.showSectionPlane) {
                Label("显示半透明截面平面", systemImage: "square.on.square.dashed")
                    .font(.subheadline)
            }
            .frame(minHeight: 44)
            Text("橙红填充即真实截面多边形；前方方块只剩框架，后方保持实体。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}


struct SectionSliderRow: View {
    @ObservedObject var store: StructureStore
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: String
    var hapticTick: Double? = nil

    var body: some View {
        VStack(spacing: 2) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text(String(format: format, value.wrappedValue))
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(Color(red: 1, green: 0.32, blue: 0.05))
            }
            Slider(value: value, in: range, step: step) { editing in
                // 拖动中粗采样+节流同步保流畅，松手精细重算；
                // 拖截面滑杆同时唤醒手柄（停手 2.5 秒自动收起）
                if editing {
                    store.beginContinuousDrag()
                    store.wakeSectionHandles()
                } else {
                    store.endContinuousDrag()
                    store.wakeSectionHandles()
                }
            }
            .onChange(of: value.wrappedValue) { newValue in
                // 跨越刻度（15°/半格）吸附震动：Pencil Pro 笔身触觉 / iPhone impact
                guard let hapticTick, store.continuousDragActive else { return }
                let tick = (newValue / hapticTick).rounded()
                if abs(newValue - tick * hapticTick) < step * 0.51 {
                    Haptics.alignment()
                }
            }
            .tint(Color(red: 1, green: 0.32, blue: 0.05))
                .frame(minHeight: 40)
        }
    }
}


struct PaletteCardView: View {
    @ObservedObject var store: StructureStore

    var body: some View {
        PanelCard(title: "颜色", icon: "paintpalette.fill") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 5), spacing: 10) {
                ForEach(0..<Palette.count, id: \.self) { index in
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) {
                            store.selectedColor = index
                        }
                        Haptics.tap()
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
                                        .transition(.scale.combined(with: .opacity))
                                }
                            }
                            .overlay {
                                Circle().strokeBorder(
                                    store.selectedColor == index ? Color.primary.opacity(0.55) : Color.primary.opacity(0.12),
                                    lineWidth: store.selectedColor == index ? 3 : 1)
                            }
                            .scaleEffect(store.selectedColor == index ? 1.12 : 1.0)
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel(Palette.names[index])
                }
            }
            Toggle(isOn: $store.autoColorByLayer) {
                Label("新块按层自动配色", systemImage: "square.3.layers.3d")
                    .font(.subheadline)
            }
            .frame(minHeight: 44)
        }
    }
}


struct LibraryCardView: View {
    @ObservedObject var store: StructureStore

    var body: some View {
        PanelCard(title: "特殊立体图形库", icon: "cube.box.fill") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(ShapeLibrary.templates) { template in
                    Button {
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                            store.addObject(name: template.name,
                                            blocks: template.make(store.selectedColor))
                        }
                        Haptics.success()
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: template.icon)
                                .font(.title3)
                                .foregroundStyle(Palette.color(store.selectedColor))
                            Text(template.name)
                                .font(.caption.weight(.semibold))
                            Text(template.note)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: 76)
                        .background(Color.primary.opacity(0.05),
                                    in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                        .foregroundStyle(.primary)
                    }
                    .buttonStyle(PressableStyle())
                }
            }
            Text("点任意图形即载入为新对象（当前颜色），可锁定后旋转拼合；三棱柱/四棱锥/楔形为阶梯近似。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}


struct PhotoCardView: View {
    @ObservedObject var store: StructureStore
    @Binding var pickerSource: ContentView.PickerSource?

    var body: some View {
        PanelCard(title: "拍照生成立体", icon: "camera.fill") {
            HStack(spacing: 8) {
                SmallButtonView(icon: "camera.fill", title: "拍照生成") {
                    pickerSource = ImagePicker.cameraAvailable ? .camera : .library
                }
                SmallButtonView(icon: "photo.on.rectangle", title: "相册选图") {
                    pickerSource = .library
                }
            }
            Text("端侧分析照片轮廓与明暗，生成方块立体（近似生成，之后可手动修正）。背景越干净、主体越突出，效果越好。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}


struct AssemblyEntryCardView: View {
    @ObservedObject var store: StructureStore
    @Binding var tab: ViewTab

    var body: some View {
        PanelCard(title: "拼合动画演示", icon: "play.rectangle.fill") {
                    Button {
                        tab = .scene3D
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                            store.startAssemblyAnimation()
                        }
                        Haptics.success()
                    } label: {
                        Label("播放拼合动画", systemImage: "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(PressableStyle())
                    .disabled(!store.hasSolidObject)
                    .opacity(store.hasSolidObject ? 1 : 0.45)
                    HStack(spacing: 8) {
                        SmallButtonView(icon: "pin.fill", title: store.hasCapturedStart ? "更新分散起点" : "保存分散起点") {
                            store.captureAssemblyStart(); Haptics.tap()
                        }
                        if store.hasCapturedStart {
                            SmallButtonView(icon: "pin.slash.fill", title: "清除起点") {
                                store.clearCapturedStart(); Haptics.tap()
                            }
                        }
                    }
                    Text(store.hasCapturedStart
                         ? "已保存手动分散起点：播放时各对象从保存位姿平滑拼到当前位姿。想换起点先摆好再点「更新分散起点」。"
                         : "播放时各对象自动散开再连贯拼回当前位姿，默认自动播放，可拖动进度、调速度。也可以先摆好分散状态点「保存分散起点」，再拼好播放。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

            AssemblySolverView(store: store, tab: $tab)
        }
    }
}

/// 自动拼合求解（v9 独立结构体，v9.3 拆分降嵌套）
struct AssemblySolverView: View {
    @ObservedObject var store: StructureStore
    @Binding var tab: ViewTab
    @State private var showSolverControls = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
                    Divider()

                    // 自动拼合求解（v9）：后台算拼法，不展示试错过程，
                    // 算出后逐个飞入正确位置
                    if store.solverRunning {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在计算拼法…")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Button {
                                store.cancelAutoAssemblySolve(); Haptics.tap()
                            } label: {
                                Text("取消")
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 40)
                                    .background(Color.primary.opacity(0.07),
                                                in: Capsule())
                            }
                            .buttonStyle(PressableStyle())
                        }
                        .frame(minHeight: 50)
                    } else {
                        Button {
                            tab = .scene3D
                            store.startAutoAssemblySolve()
                            Haptics.tap()
                        } label: {
                            Label("自动拼合求解", systemImage: "wand.and.stars")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 50)
                                .background(Color.orange,
                                            in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(PressableStyle())
                    }
                    Button {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                            showSolverControls.toggle()
                        }
                    } label: {
                        HStack {
                            Text("求解选项").font(.subheadline)
                            Spacer()
                            Image(systemName: showSolverControls ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .frame(minHeight: 36)
                    }
                    .buttonStyle(PressableStyle())
                    if showSolverControls {
                    Toggle(isOn: $store.solverPreferCube) {
                        Text("优先拼成正方体").font(.subheadline)
                    }
                    .disabled(store.solverRunning)
                    Toggle(isOn: $store.solverAllowMirror) {
                        Text("允许镜像翻转").font(.subheadline)
                    }
                    .disabled(store.solverRunning)
                    if !store.solverResultText.isEmpty {
                        Label(store.solverResultText, systemImage: "checkmark.seal.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.orange)
                    }
                    Text("给几个方块多面体，自动算出无重叠拼成长方体/正方体的拼法，算好后逐个飞入正确位置；曲面体不参与。结果可撤销。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
        }
    }
}


struct AssemblyCardView: View {
    @ObservedObject var store: StructureStore

    var body: some View {
        PanelCard(title: "拼合动画", icon: "play.rectangle.fill") {
            HStack(spacing: 12) {
                Button {
                    store.toggleAssemblyPlay(); Haptics.tap()
                } label: {
                    Image(systemName: store.assemblyPlaying ? "pause.fill" : "play.fill")
                        .font(.title3.weight(.bold))
                        .frame(width: 56, height: 56)
                        .background(Color.accentColor, in: Circle())
                        .foregroundStyle(.white)
                        .shadow(color: Color.accentColor.opacity(0.35), radius: 10, y: 5)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(store.assemblyPlaying ? "暂停" : "播放")
                Button {
                    store.restartAssembly(); Haptics.tap()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.body.weight(.semibold))
                        .frame(width: 48, height: 48)
                        .background(Color.primary.opacity(0.07), in: Circle())
                        .foregroundStyle(.primary)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("重播")
                VStack(alignment: .leading, spacing: 1) {
                    Text(store.assemblyProgress >= 0.999 ? "拼合完成" : (store.assemblyPlaying ? "拼合中…" : "已暂停"))
                        .font(.subheadline.weight(.semibold))
                    Text("进度 \(Int(store.assemblyProgress * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            // 可拖动进度条 scrub 到任意进度
            Slider(value: Binding(get: { store.assemblyProgress },
                                  set: { store.scrubAssembly(to: $0) }),
                   in: 0...1)
                .frame(minHeight: 44)
            HStack {
                Text("分散").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Text("拖动进度条可停在任意一步").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Text("拼合").font(.caption2).foregroundStyle(.secondary)
            }
            // 速度调节
            VStack(spacing: 2) {
                HStack {
                    Text("播放速度").font(.subheadline)
                    Spacer()
                    Text(String(format: "%.2gx", store.assemblySpeed))
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
                Slider(value: $store.assemblySpeed, in: 0.25...2.5, step: 0.25)
                    .frame(minHeight: 40)
                HStack(spacing: 8) {
                    ForEach([0.5, 1.0, 1.5, 2.0], id: \.self) { speed in
                        Button {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                store.assemblySpeed = speed
                            }
                        } label: {
                            Text(String(format: "%gx", speed))
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 38)
                                .background(abs(store.assemblySpeed - speed) < 0.01
                                            ? Color.accentColor.opacity(0.18)
                                            : Color.primary.opacity(0.06),
                                            in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                .foregroundStyle(abs(store.assemblySpeed - speed) < 0.01
                                                 ? Color.accentColor : Color.primary)
                        }
                        .buttonStyle(PressableStyle())
                    }
                }
            }
            Button {
                withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                    store.endAssemblyAnimation()
                }
                Haptics.tap()
            } label: {
                Label("退出演示，恢复编辑", systemImage: "xmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Color.primary.opacity(0.07),
                                in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .foregroundStyle(.primary)
            }
            .buttonStyle(PressableStyle())
        }
    }
}


struct CardsCardView: View {
    @ObservedObject var store: StructureStore
    @Binding var cardNameText: String
    @Binding var cardNoteText: String
    @Binding var showSaveCardSheet: Bool
    @Binding var pendingOpenCard: SavedCard?
    @Binding var pendingDeleteCard: SavedCard?
    @Binding var editingCard: SavedCard?

    var body: some View {
        PanelCard(title: "题卡（保存作品）", icon: "rectangle.stack.fill") {
            Button {
                cardNameText = "题卡\(store.cards.count + 1)"
                cardNoteText = ""
                showSaveCardSheet = true
            } label: {
                Label("把当前立体存为题卡", systemImage: "plus.rectangle.on.rectangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Color.accentColor.opacity(0.14),
                                in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(PressableStyle())
            .disabled(!store.hasSolidObject)
            .opacity(store.hasSolidObject ? 1 : 0.45)
            if store.cards.isEmpty {
                Text("还没有题卡。搭好立体、截好截面后存一张，下次打开连截面和视角一起恢复。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(store.cards) { savedCard in
                SavedCardRowView(savedCard: savedCard, pendingOpenCard: $pendingOpenCard, pendingDeleteCard: $pendingDeleteCard, editingCard: $editingCard, cardNameText: $cardNameText, cardNoteText: $cardNoteText)
            }
        }
    }
}


struct SavedCardRowView: View {
    let savedCard: SavedCard
    @Binding var pendingOpenCard: SavedCard?
    @Binding var pendingDeleteCard: SavedCard?
    @Binding var editingCard: SavedCard?
    @Binding var cardNameText: String
    @Binding var cardNoteText: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: savedCard.hasSection ? "scissors" : "cube.fill")
                .font(.body.weight(.medium))
                .frame(width: 40, height: 40)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(savedCard.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(cardSubtitle(savedCard))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            Menu {
                Button {
                    pendingOpenCard = savedCard
                } label: { Label("打开题卡", systemImage: "folder.fill") }
                Button {
                    editingCard = savedCard
                    cardNameText = savedCard.name
                    cardNoteText = savedCard.note
                } label: { Label("改名/备注", systemImage: "pencil") }
                Button(role: .destructive) {
                    pendingDeleteCard = savedCard
                } label: { Label("删除题卡", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.body)
                    .frame(width: 44, height: 44)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.04),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onTapGesture { pendingOpenCard = savedCard }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private func cardSubtitle(_ savedCard: SavedCard) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日 HH:mm"
        var parts = ["\(savedCard.objectCount) 个对象 · \(savedCard.blockCount) 块"]
        if savedCard.hasSection { parts.append("含截面") }
        parts.append(formatter.string(from: savedCard.createdAt))
        if !savedCard.note.isEmpty { parts.append(savedCard.note) }
        return parts.joined(separator: " · ")
    }
}


struct StructureCardView: View {
    @ObservedObject var store: StructureStore
    @Binding var showClearConfirm: Bool

    var body: some View {
        PanelCard(title: "结构", icon: "building.2.fill") {
            Stepper(value: $store.gridSize, in: 4...12) {
                Label("底板 \(store.gridSize) × \(store.gridSize)", systemImage: "square.grid.3x3")
                    .font(.subheadline)
            }
            .frame(minHeight: 44)
            HStack(spacing: 8) {
                SmallButtonView(icon: "arrow.uturn.backward", title: "撤销") { store.undo() }
                    .opacity(store.canUndo ? 1 : 0.4)
                    .disabled(!store.canUndo)
                SmallButtonView(icon: "arrow.uturn.forward", title: "重做") { store.redo() }
                    .opacity(store.canRedo ? 1 : 0.4)
                    .disabled(!store.canRedo)
                SmallButtonView(icon: "sparkles", title: "示例") {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                        store.loadExample()
                    }
                }
                SmallButtonView(icon: "trash", title: "清空", tint: .red) {
                    showClearConfirm = true
                }
            }
        }
    }
}

// MARK: - 拍照生成设置页

struct PhotoGenerateSheet: View {
    @ObservedObject var store: StructureStore
    let image: UIImage
    @Environment(\.presentationMode) private var presentationMode

    @State private var style: VoxelStyle = .upright
    @State private var resolution: Double = 24
    @State private var maxDepth: Double = 4
    @State private var threshold: Double = 0.18
    @State private var invert = false
    @State private var previewCount: Int = 0
    @State private var previewToken: Int = 0
    @State private var generating = false

    private var params: PhotoVoxelizer.Params {
        PhotoVoxelizer.Params(resolution: Int(resolution),
                              maxDepth: Int(maxDepth),
                              threshold: threshold,
                              invert: invert,
                              style: style)
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 16) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 280)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08)))
                        .shadow(color: .black.opacity(0.10), radius: 14, y: 6)

                    Picker("生成方式", selection: $style) {
                        ForEach(VoxelStyle.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)

                    paramSlider(title: "精细度（网格宽）", value: $resolution,
                                range: 12...32, step: 4, format: "%.0f 格")
                    paramSlider(title: style == .upright ? "拉伸深度" : "浮雕高度",
                                value: $maxDepth, range: 1...8, step: 1, format: "%.0f 块")
                    paramSlider(title: "轮廓灵敏度", value: $threshold,
                                range: 0.05...0.5, step: 0.01, format: "%.2f")

                    Toggle(isOn: $invert) {
                        Label("反转前景/背景", systemImage: "circle.lefthalf.filled")
                            .font(.subheadline)
                    }
                    .frame(minHeight: 44)

                    Text("预计生成约 \(previewCount) 块。这是端侧近似生成：按轮廓与明暗拼搭，颜色取照片近似色；生成后可用添加/删除/上色手动修正。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Button {
                        generate()
                    } label: {
                        if generating {
                            ProgressView()
                                .frame(maxWidth: .infinity, minHeight: 54)
                        } else {
                            Label("生成为新对象", systemImage: "cube.box.fill")
                                .font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 54)
                        }
                    }
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                    .foregroundStyle(.white)
                    .buttonStyle(PressableStyle())
                    .disabled(generating || previewCount == 0)
                    .opacity(previewCount == 0 ? 0.45 : 1)
                }
                .padding(20)
                .animation(.spring(response: 0.35, dampingFraction: 0.85), value: style)
            }
            .navigationTitle("拍照生成立体")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { presentationMode.wrappedValue.dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .onAppear { refreshPreview() }
        .onChange(of: style) { _ in refreshPreview() }
        .onChange(of: resolution) { _ in refreshPreview() }
        .onChange(of: maxDepth) { _ in refreshPreview() }
        .onChange(of: threshold) { _ in refreshPreview() }
        .onChange(of: invert) { _ in refreshPreview() }
    }

    private func paramSlider(title: String, value: Binding<Double>,
                             range: ClosedRange<Double>, step: Double,
                             format: String) -> some View {
        VStack(spacing: 2) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text(String(format: format, value.wrappedValue))
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }
            Slider(value: value, in: range, step: step)
                .frame(minHeight: 40)
        }
    }

    private func refreshPreview() {
        previewToken += 1
        let token = previewToken
        let currentParams = params
        let source = image
        DispatchQueue.global(qos: .userInitiated).async {
            let blocks = PhotoVoxelizer.voxelize(image: source, params: currentParams)
            DispatchQueue.main.async {
                if token == previewToken {
                    previewCount = blocks.count
                }
            }
        }
    }

    private func generate() {
        generating = true
        let currentParams = params
        let source = image
        DispatchQueue.global(qos: .userInitiated).async {
            let blocks = PhotoVoxelizer.voxelize(image: source, params: currentParams)
            DispatchQueue.main.async {
                generating = false
                if blocks.isEmpty {
                    store.toast = "没识别出轮廓，调一下灵敏度或换张背景干净的照片"
                } else {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                        store.addObject(name: "拍照生成", blocks: blocks)
                    }
                    Haptics.success()
                }
                presentationMode.wrappedValue.dismiss()
            }
        }
    }
}
