# 立方截面 v7 实现说明

针对少爷 2026-12-27 09:50 真机反馈两条。版本 7.0（build 7），
部署目标仍 iOS 16。箭头 gizmo 设计他点名好评，本版不动手柄/箭头。

## 1. 圆的截面不再像微积分切片（解析光滑截面）

根因：旧版曲面体截面在截面平面内 0.05 格距采样、内部格行合并成
四边形条带填充，圆边缘阶梯锯齿；且被切曲面体整只 ghost 半透明，
橙红填充糊住整球。

新实现（CurvedSolids.swift `sectionMesh`，替代 `sectionFill`）：

- **球**：真圆。圆心为球心在平面上的投影，半径 sqrt(R²-d²)，
  128 段（拖动中 64）质心扇形三角化，白描边光滑圆环线。
- **圆柱/圆台/空心管道（回转体）**：平面内建坐标 (s,t)，s 在轴
  平面内、t 垂直轴平面。由回转对称性截面关于 t=0 对称，边界
  t=±sqrt(g(s))，其中 g(s)=r(y(s))²-x(s)² 是 s 的二次函数
  （r(y) 线性、x(s)/y(s) 线性）。解析求根得 s 区间（与轴向
  y∈[-h/2,h/2] 求交），Chebyshev 节点采样边界（端点加密，
  竖直切线处不粗糙）。圆/椭圆/矩形/梯形/斜切曲线全部光滑；
  管道内壁同法得内轮廓作孔，环形面/双矩形由此而来
  （内轮廓恒在外轮廓内，数学上保证）。
- **圆环**：隐式函数 f(s,t)=(sqrt(x²+t²)-R)²+y²-a² 的零等值线
  marching squares 追踪（160×160 网格，边上线性插值定位交点，
  不是阶梯填充），鞍点按中心符号配对防自交，线段拼接成闭合
  轮廓后 Chaikin 平滑一轮 + Douglas-Peucker 简化。双圆/环形/
  单区域/花生形均可。
- **通用三角化**：按包含深度分外轮廓/孔；凸轮廓质心扇形；
  单孔双凸（管道环形）绕孔质心极角重采样做环带条带；
  其余（圆环非凸/多孔）孔桥接 + 耳切。方块截面原逻辑不变。
- **被切曲面体呈现**：新增 `.cut` 样式——保持自身实体色，
  SCNMaterial shaderModifiers（geometry 算世界坐标有符号距离
  varying，fragment 对截面前方片元 discard_fragment）按截面
  平面真实裁掉前方，后方实体 + 橙红截面面，球体颜色可辨，
  不再整只半透明。品红特征轮廓线同样带裁剪 shader，只剩后方。
  前方整只挡截面的仍为 ghost 框架透明，逻辑与方块一致。
  clipPlane uniform 在 updateSectionVisuals 统一更新到所有
  裁剪材质（注册表 clipMaterials）。
- 流畅：解析轮廓每帧仅数百点；拖动中边界 64 段、圆环网格
  80×80，松手恢复 128 段/160×160。几何不缓存（平面每帧变），
  但计算量远小于旧采样（旧版每帧数千格包含测试）。

公式验证：Python 端口对圆柱/圆台/管道随机平面 6 组，解析面积
（∫2sqrt(g)ds）与 900×900 数值包含积分误差 <0.2%。

## 2. 自动拼合逐个顺序拼（不再三个同时）

- 旧版错峰 stagger 最大 0.09，三件几乎同时飞。v7 时间轴按
  对象数等分时间槽：每件在自己的槽内前 85% 飞行落位、后 15%
  停顿，下一个才出发（Models.assemblyPose）。
- 总时长随对象数分配：每件约 1.7 秒（含停顿），上限约 9 秒；
  单对象时长/行为不变（3.2 秒）。
- 进度拖动/速度/播放暂停/重播保持可用：scrub 时各对象状态
  按顺序时间轴映射（已落位的在终点、未出发的在起点、当前件
  在途中）。
- 落位反馈：播放中每件落位触发 Haptics.alignment（Pencil Pro
  笔身触觉/iPhone impact）+ 节点 1.045 倍轻微缩放脉冲；
  scrub 回退重置计数，重播到该件再触发。完成时 success 震动不变。

## 文件变更
- CubelingPlus/CurvedSolids.swift：sectionFill 采样填充删除，
  新增 sectionMesh 解析轮廓 + 等值线追踪 + 通用三角化。
- CubelingPlus/SceneView.swift：Style 新增 .cut；裁剪 shader 与
  clipPlane 注册表/更新；轮廓线 clipped 变体；截面填充消费
  三角网格；拼合落位震动/脉冲。
- CubelingPlus/Models.swift：assemblyDuration 随件数分配、
  assemblyFlightFraction、assemblyLandedCount、顺序时间槽位姿。
- project.yml：7.0（build 7）。README 同步。

## 静态自查与编译风险（无本地 Swift 编译器）
- 全部 Swift 文件括号/圆括号/方括号平衡为 0；sectionFill 无残留
  引用；Style 两处 switch 穷举（含 .cut）。
- shaderModifiers：u_modelTransform 为 SceneKit 文档 uniform，
  geometry→fragment 自定义 varying 为社区验证用法，
  discard_fragment() 为 SceneKit 内置函数；uniform vec4 clipPlane
  经 setValue(NSValue(scnVector4:), forKey:) 赋值。
  **运行时风险**：shader 若编译失败，SceneKit 通常回退默认材质
  或渲染异常，Swift 编译期查不出——需真机确认被切球体为
  「后方实体色 + 橙红圆截面」；若异常，优先查此 shader。
- 耳切/桥接为纯 Swift 数学，无新 API；圆环极端平面（相切、
  过环心等）轮廓可能退化，已有面积/点数过滤与耳切死循环兜底，
  最坏情况截面填充缺一小块，不崩溃。
- 真机手感（截面拖动流畅度、逐个拼合节奏、落位震动）待少爷
  iPad + Pencil Pro 试用确认。

## 3. Pencil 捏合浮动工具条（原生 contextual palette 样式）

少爷 2026-12-27 09:54 要求：捏合 Pencil 像原生那样弹工具，
并纠正为原生浮动工具条（非环形）。

- 捏合 Apple Pencil Pro（onPencilSqueeze，iPadOS 18+ #available
  守卫，`if case .ended = phase`）唤出横向胶囊浮条，液态玻璃
  （复用 LiquidGlass），弹性展开（spring 从笔尖上方缩放淡入）；
  再次捏合/点条外收起。原「捏合循环切模式」已改为弹浮条。
- 跟随笔尖：onContinuousHover 记录 Pencil 悬停点，浮条出现在
  笔尖上方居中并钳制在画布内（锚点靠左时整体右移，避开左手
  腕区，左撇子友好）；无悬停位置时画布上方居中。上方放不下
  自动改到笔尖下方。
- 内容一排紧凑：模式组 5 个（查看/添加/删除/上色/选截面点，
  当前模式 accent 高亮白字）+ 分隔线 + 动作组 5 个（撤销/重做/
  正对截面/清截面/存题卡，不可用时变灰禁用）。图标+小字。
  窄屏一排放不下自动两行（模式一行、动作一行）。
- 交互：点选执行并收起 + Pencil 触觉（Haptics.alignment）；
  悬停高亮放大预览；点外收起不压暗画面（原生行为）。
- 无 Pencil/低版本：面板原有模式切换入口不变；画布右下角加
  手动唤出按钮（pencil.and.scribble），手指用户同样可用。

### 拓展方法（数据驱动）
工具清单在 ContentView.paletteItems，浮条组件在
CubelingPlus/PencilPalette.swift。加工具只加一项：
PaletteItem(id:title:icon:group:isSelected:isEnabled:action:)，
group=.mode 进模式组、.action 进动作组，分隔线/一排或两行
自动排布。加第三组：给 PaletteGroup 加 case（allCases 顺序
即显示顺序）即可，无需改排布代码。

### 静态自查（本节）
- onPencilSqueeze 仍在 iOS 18 守卫内、phase 用 if case 匹配；
  onContinuousHover/onHover 为 iOS 16 可用；SF Symbol 均用
  iOS 16 已有图标。括号平衡见交付报告。
- 真机待确认：捏合弹出位置与手感、悬停高亮、浮条是否挡模型。
