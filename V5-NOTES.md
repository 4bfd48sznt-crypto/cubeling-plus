# 立方截面 v5 实现说明

针对少爷 2026-12-26 23:40 反馈：新建对象第一块落点、液态玻璃、
更流畅目标 120 帧。版本 5.0（build 5），部署目标仍 iOS 16。

## 1. 新建空对象，第一块由用户点选
- 删除「新建对象自动在底板中央生成第一块」：新建为空对象，自动选中
  并切到「添加」模式，toast+状态条+对象列表三处明确提示
  「点底板或已有物体表面，你点的位置就是第一块」。
- 落点三路：点底板落在点击格（该列叠高逻辑不变）；点已有方块任意面，
  第一块落在该面外侧相邻格（世界中心换算回空对象局部格坐标，
  计入对象平移/姿态）；点曲面体表面沿法向外推吸附到最近格中心。
  放下后 toast 确认「第一块已放在你点的位置」。
- 入口核查：只有「新建空对象」空起步；图形库/拍照生成/复制/题卡打开
  保持原有内容不变。空对象可删除/复制/重命名/锁定；列表副标题
  「空对象 · 待放第一块」、状态条标题带「（空对象）」。
- 空对象不参与拼合动画（不占错峰名额）、不计重叠、不触发截面异常；
  全部为空时拼合/存题卡按钮禁用并提示；旋转/翻转空对象有明确提示；
  切换对象、撤销/重做、持久化均兼容（存档格式不变）。

## 2. 液态玻璃 UI
- 统一 LiquidGlass 修饰器：iOS 26+ 用系统 glassEffect(.regular，
  可 tint/interactive，#available 守卫）；iOS 16~25 回退
  ultraThinMaterial + 顶部渐变高光 + 边缘描边 + 柔和阴影的近似玻璃。
- 应用面：控制面板、全部卡片、状态条、页签胶囊、工具栏圆钮、
  toast、新建空对象按钮（accent tint）、小按钮（interactive）。
  模式选中态保留实色（查看蓝/编辑橙）保可读性，未选态加玻璃描边。
- 深浅色自适应（高光强度按 colorScheme 调整），文字对比优先，不花哨。
- 注意：glassEffect 编译需要 iOS 26 SDK（Codemagic xcode: latest 应满足）；
  若构建机 Xcode 过旧会编译报错，届时需升级 Codemagic Xcode 版本，
  运行时最低版本仍是 iOS 16，不受影响。

## 3. 流畅优化，目标 120 帧
- SCNView preferredFramesPerSecond = 120；拼合动画 CADisplayLink
  preferredFrameRateRange 80~120（preferred 120）；Info.plist 加
  CADisableMinimumFrameDurationOnPhone，iPhone Pro 解锁 120 帧。
- 如实说明：少爷的 iPad Air M2 屏幕为 60Hz，120 帧在 ProMotion
  设备（iPad Pro/iPhone Pro）生效；Air 上目标是稳定 60 满帧不掉帧，
  UI 不虚假宣传帧率。
- 继续优化：滑杆拖动场景同步节流 30->60fps（120Hz tick 减半，
  相机/动画仍可 120）；重叠计数拖动中用缓存不再全量哈希+分桶；
  曲面体几何/材质/轮廓线按参数+颜色+样式缓存，截面分类翻转
  不再重建高分段几何；截面填充/描边/选点连线材质共享；
  方块节点键缓存免拼 UUID 字符串；截面数组预留容量/复用容量；
  几何材质共享、增量同步、静止不重绘、拖动零 SwiftUI 高频刷新保留。
- 上限仍 2000 块；接近上限且开截面时滑杆同步约 60fps、松手精确。
  真机帧率未经实测，以少爷 iPad 试用为准。

## 兼容与文件变更
- 存档 structure-v2.json / cards-v1.json 不变，空对象可正常存取。
- Models.swift：isEmpty/hasSolidObject、addObject 空起步、
  placeFirstBlockInSelectedEmptyObject 落点换算、拼合/题卡空对象守卫、
  重叠拖动缓存。SceneView.swift：120 帧、空对象第一块点按三路、
  曲面体几何材质缓存、共享截面材质、键缓存、节流 60fps。
  ContentView.swift：LiquidGlass 修饰器与全界面应用、空对象标识与提示。
  project.yml：5.0（build 5）+ CADisableMinimumFrameDurationOnPhone。
