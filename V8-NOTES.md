# 立方截面 v8 实现说明

针对少爷 2026-12-27 10:07 真机反馈三条。版本 8.0（build 8），
部署目标仍 iOS 16。未推送、未打包（本地源码）。

## 1. 截面颜色不区分（整球品红）——弃 shader，改 CPU 几何裁剪

根因：v7 被切曲面体用 SCNMaterial shaderModifiers
（geometry 算有符号距离 varying、fragment discard_fragment）
裁掉截面前方。真机截图球体整只品红、看不到橙红截面——
品红是 shader 运行时编译失败时 SceneKit 的回退色，v7-NOTES
里标注的运行时风险实锤；橙红填充被品红球体盖住。

修法（宁可简单可靠，彻底不用 shader）：

- **CPU 几何裁剪**（SceneView.SharedAssets.clippedCurvedGeometry）：
  五种曲面体（球/圆柱/圆台/圆环/空心管道）生成参数化三角网格
  （解析法线，与原生几何同尺寸同朝向、轴为 Y），逐三角
  Sutherland–Hodgman 按截面平面裁剪，保留后方（n·q<=d，
  与方块分类/截面填充同一约定，常规平面/三点/两点/翻转保留侧
  全部走同一 currentPlane，逻辑一致）。后方保持自身实体色，
  前方真实消失，v7 解析橙红填充盖住切口、白描边光滑。
- 同步指纹含截面平面局部方程（量化），平面一动重裁；
  拖动中 coarse 降段数（球 36×24 等），松手精细重裁；
  单条缓存避免同平面重复裁剪。网格数千三角，纯 CPU 数学，
  无运行时编译风险。
- 轮廓线同样 CPU 裁剪线段（clippedOutlineGeometry），
  只留后方，颜色改自身深色（不再用品红，避免与选点标记混淆）。
- 截面填充材质自发光拉满橙红、写深度；填充/描边沿法向
  微抬 0.003/0.006，避免与切口边缘 z-fighting。
- 方块截面颜色逻辑不变（作参照，未动）。
- 数学验证：Python 端口同算法裁球（R=1.6、平面 x=0.38，
  即截图参数），裁剪后球面面积与解析球带面积误差 0.14%；
  截面圆半径 1.554，与 sectionMesh 真圆一致，切口严丝合缝。

## 2. 工具栏 Pencil 点不到（冲突）——四处一起修

根因（叠加）：

1. **锚点绑实时悬停点**（主因）：v7 调板 anchor 直接用
   lastPencilHover，onContinuousHover 持续更新——笔一移动
   浮条跟着跑，工具永远不在笔下，自然点不中。
2. 全屏 Color.clear 点外关闭层与按钮/画布手势抢事件。
3. 浮条容器 interactive glassEffect 自带手势吞子按钮点击。
4. 每按钮独立 onHover 多个识别器与 Pencil 点按冲突；
   画布 CubeSCNView touchesBegan/相机手势同时接事件。

修法：

- 打开调板瞬间冻结锚点 paletteAnchor，打开期间悬停不再更新
  锚点，调板纹丝不动，笔/手指都能点中每个工具。
- 去掉全屏透明层：点外关闭改为容器 simultaneousGesture
  按落点与弧心/工具距离判定，不抢按钮点击，点弧外才收起。
- 弧带只用非交互液态玻璃（ultraThinMaterial），不吞点击。
- 悬停改为调板级单个 onContinuousHover，按距离算最近工具
  放大预览；按钮 contentShape(Circle) 明确命中区 54pt。
- 调板打开时画布 allowsHitTesting(false)，SceneView 触摸/
  相机手势不抢调板区域；关闭后恢复。浮条区域事件不穿透画布。

## 3. 原生弧形工具调板（重做 PencilPalette）

按 Apple Pencil Pro 原生捏合调板：笔尖处弹出圆弧，
先显示最近 3 个工具，沿弧拖动展开全部。

- **折叠态**：弧半径 98pt、张角 84°，显示最近使用的 3 个工具
  （@AppStorage 持久化记录，点选即更新；无记录默认
  查看/添加/选截面点）。中心（笔尖处）展开钮。
- **展开**：沿弧带拖动超过阈值，或点中心展开钮，
  弹性展开全部 10 个（模式 5 + 动作 5，清单顺序）；
  弧半径 150pt、张角按项数自适应（相邻弧距 ≥ 工具直径，
  10 件张角 190°、弧距约 55pt）。中心钮变 ✕ 可收回折叠态。
- 工具 54pt 圆钮（图标+小字），选中 accent 高亮白字，
  不可用变灰禁用，悬停放大 1.14 预览，点选执行+触觉+收起，
  点弧外/再捏合收起。弧带液态玻璃底，工具 spring 错峰弹出。
- **弧向自动翻转避边**：锚点靠上弧朝下、靠下弧朝上；
  左撇子默认弧偏右上避开左手腕，锚点靠右缘自动镜像偏左；
  整体钳制偏移保证工具不溢出画布。
- 手动唤出按钮保留（画布右下角），无悬停位置时弧心在
  画布中下部、弧朝上展开。数据驱动不变：ContentView.paletteItems
  加一项即上弧，展开张角自动适配。

## 文件变更

- CubelingPlus/SceneView.swift：删 shader 裁剪全套
  （applyClipShader/updateClipPlane/clipMaterials）；
  新增 clippedCurvedGeometry 参数化网格+CPU 裁剪、
  clippedOutlineGeometry 线段裁剪；同步指纹含平面；
  填充材质自发光拉满+深度，填充/描边微抬防 z-fighting。
- CubelingPlus/PencilPalette.swift：整文件重写为弧形调板
  （最近 3 个/沿弧拖动展开/弧向翻转/点击冲突修复）。
- CubelingPlus/ContentView.swift：冻结 paletteAnchor、
  调板打开关画布 hitTesting、悬停打开期间不更新锚点、
  默认弧心位置与文案。
- project.yml：8.0（build 8）。README 同步。

## 静态自查与风险（无本地 Swift 编译器）

- 全部 Swift 文件括号/圆括号/方括号平衡为 0；
  shaderModifiers/applyClipShader/clipPlane/discard_fragment
  无残留引用；curvedOutlineGeometry 新签名调用点已同步。
- CPU 裁剪数学经 Python 端口验证（见上）；弧形布局坐标
  经 Python 模拟：折叠弧距 70pt、展开 10 件弧距 55pt，
  均大于工具直径 54pt 不重叠。
- 新 API 均为 iOS 16 可用（AppStorage/onContinuousHover/
  simultaneousGesture/ultraThinMaterial 作 ShapeStyle）；
  onPencilSqueeze 仍 iOS 18 守卫 + if case 匹配，未动。
- 风险：参数化网格与原生几何的视觉一致性（法线/分段）
  待真机看；拖动重裁数千三角的帧率待真机确认（已 coarse
  降段+节流同步）；弧形调板展开手势与点外关闭的落点判定
  待真机 Pencil 实测；展开弧两端工具低于笔尖（张角 190°），
  若少爷觉得别扭可收张角加大半径。
