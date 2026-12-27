# 立方截面 v6 实现说明

针对少爷 2026-12-27 上午反馈的五条问题 + 旋钮自动收起 +
箭头拖移截面（Fusion 360 式 gizmo）+ Apple Pencil Pro 优化。
版本 6.0（build 6），部署目标仍 iOS 16。先在 Web 版验证过
交互方案，本版同步进 App（Pencil 触觉/悬停/捏合为 App 独有）。

## 1. 实底按钮白字
- 「新建空对象」原为 accent tint 玻璃 + accent 文字，蓝底蓝字看不见；
  改为 accent 实底 + 白字白图标。全站排查：播放拼合动画、题卡保存、
  拍照生成、演示播放钮等实底按钮原本即白字，确认无同类问题；
  accent 文字只保留在浅色底（opacity 0.12~0.16）上，对比度足够。

## 2. 右侧面板滚动穿模修复
- ScrollView 加 clipShape(Rectangle) 严格裁剪 + 上下渐变 mask
  （顶部/底部 3.5% 渐隐过渡）+ 隐藏滚动指示器，
  内容不再压到面板边缘外叠层。

## 3. 震动反馈（Pencil Pro 笔身触觉）
- iPad 无震动马达：iPadOS 18+ 用 UICanvasFeedbackGenerator，
  吸附到位=alignmentOccurred、形状变化/完成=pathCompleted，
  #available 守卫，低版本静默；iPhone 用 UIImpactFeedbackGenerator
  （吸附 medium、形状变化 heavy）。两类各自节流（70/90ms）防连震。
- 触发点：拖圆球吸附 15°/法线对齐坐标轴、拖箭头吸附半格层面、
  拖动中截面形状变化（被切块数/填充顶点数签名变化）、松手完成、
  控制台滑杆跨刻度（转角 15°、平移半格）、单击箭头翻转、捏合切模式。

## 4. 丝滑流畅
- 保留既有优化（120 帧目标、滑杆同步节流 60fps、几何/材质缓存、
  拖动粗采样松手精细、增量同步、静止不重绘）。
- 手柄拖动走 continuousDragActive 同路：同步节流 + 曲面粗采样；
  顶部读数只在取整值变化时回写 SwiftUI；手柄外观动画走
  SCNTransaction 不触发 SwiftUI 重绘；悬停预览只更新一个节点。

## 5. 三点定面单点拖动旋转截面
- 选满 3 点后三点变粉色圆球手柄（白环 billboard、穿透显示
  readsFromDepthBuffer=false、触控半径 48pt、随相机距离缩放保屏幕尺寸）。
- 按住一个拖：另两点连成转轴，屏幕位移投影到被拖点切线方向
  换算转角，截面绕轴旋转、橙红填充实时更新；拖时手柄放大变橙、
  相机锁定（CubeSCNView touchesBegan 命中手柄即接管，未命中走
  SceneKit 原生相机）、顶部角度读数。
- 吸附：每 15°（±3°）+ 法线对齐坐标轴（±5° 内搜索最对齐角，
  差 <4° 吸附），吸附震动。控制台新增「拖圆球绕另两点旋转」
  滑杆（-180~180°）与拖点双向同步；换拖另一个点先把旋转角
  烘焙进被拖点坐标，平面不跳变。状态入撤销快照与题卡
  （SectionState 新增可选字段，旧题卡兼容）。

## 6. 旋钮自动收起
- 截面建立/拖动/松手/拖滑杆/触碰/悬停时保持大圆球并重置计时；
  停手 2.5 秒后 0.6 秒 easeInOut 缓动缩小到 0.38 倍、半透明，
  变回小圆点不挡看图；命中区 48pt 不变，视觉小也好抓；
  转视角不误唤醒。箭头同规则（收起 0.55 倍、35% 不透明）。

## 7. 箭头拖移截面（Fusion 360 式 gizmo）
- 截面中心双向橙色箭头沿法线（两点/三点/常规平面都适用），
  拖它截面沿法线平移，屏幕位移投影到法线方向换算距离；
  吸附半格层面对齐位置（±0.09）+ 震动；顶部平移距离读数；
  控制台「截面平行移动」滑杆双向同步（常规平面也新增此滑杆）；
  单击箭头翻转保留侧并抑制随后的 tap 选对象。
- 拖球转、拖箭头移，互不冲突（命中优先圆球）。

## 8. Apple Pencil 优化
- 悬停预览：添加模式笔悬停显示半透明落点方块（点面相邻格/
  底板叠高/空对象第一块三路与点按一致）；选截面点模式显示
  半格吸附点预览。UIHoverGestureRecognizer，鼠标悬停同样生效。
- 捏合笔身（onPencilSqueeze，iPadOS 18+ 守卫）依次切换
  查看->添加->删除->上色->选截面点，toast 提示 + 触觉确认。
- Pencil 拖手柄与手指同路（UITouch 统一处理），48pt 命中区对笔尖宽容。

## 兼容与文件变更
- 存档 structure-v2.json 不变；题卡 SectionState 新增可选
  rotation/dragIndex，旧题卡可正常打开。
- Models.swift：sectionRotation/sectionDragIndex/读数/唤醒信号、
  sectionHandlePoints/转轴/烘焙、快照与题卡读写、选满唤醒。
- SceneView.swift：Haptics 重写（Pencil 触觉+iPhone impact）、
  CubeSCNView 触摸接管、圆球/箭头 gizmo、拖转/拖移数学与吸附、
  自动收起状态机、悬停预览、形状变化震动签名。
- ContentView.swift：新建按钮白字、面板裁剪渐变、顶部读数、
  旋转滑杆、滑杆刻度震动+唤醒、捏合切模式。
- project.yml：6.0（build 6）。

## 编译风险点（无本地 Swift 编译器，静态自查）
- UICanvasFeedbackGenerator/alignmentOccurred/pathCompleted：
  iPadOS 18 API，已 #available(iOS 18.0, *) 守卫；
  编译需 iOS 18+ SDK（Codemagic xcode: latest 满足，glassEffect
  本就要求 iOS 26 SDK）。
- onPencilSqueeze：iPadOS 18 守卫内使用，phase 与 .ended 比较。
- UIHoverGestureRecognizer、SCNTorus、readsFromDepthBuffer、
  projectPoint、scrollIndicators 均为 iOS 16 可用 API。
- 真机手感（拖转灵敏度、Pencil 震动强度、悬停预览）未经实测，
  以少爷 iPad + Pencil Pro 试用为准。
