# 立方截面 CubelingPlus

类似 Cubeling 的立方体搭建教育 app，SwiftUI + SceneKit 原生实现，无第三方依赖。
iOS 16+，iPhone / iPad 通用。Bundle ID：`com.haoxiang.cubelingplus`。

在 Cubeling 的 3D 搭建、平面图、三视图基础上，新增两项核心功能：**截面**与**颜色区分**。

## 功能

### 3D 搭建
- 底板网格默认 8×8，可调 4–10；最高 10 层。
- 搭建模式：点底板或立方体顶面加块；长按删块；单指旋转、双指缩放（SceneKit 原生相机控制）。
- 改色模式：点已有块改成当前颜色；删除模式：点块删除。
- 撤销 / 重做（100 步）、清空（二次确认）、一键示例结构。
- 「等轴测」按钮把相机动画移到等轴测角度。
- 自动保存到本地文件（Codable JSON），重开恢复。

### 颜色区分
- 10 色调色板（红橙黄绿青蓝紫粉棕灰），新块用当前色，已有块可点选改色。
- 「按层自动配色」开关：开启时全部块按层重涂，之后新块自动按层取色。
- 平面图、三视图均带颜色；截面切到的块用品红高亮，与调色板明显区分。

### 截面（核心）
用法：控制面板「截面」卡片选 X / Y / Z 轴 → 拖滑杆移动截面位置（步进 0.25，
停在半块处能看到剖面线截面；「居中」一键到中间）→ 选另一侧「隐藏」或「半透明」→
可开「只看截面层」只显示截面所在层/列/排。

原理：逐块显隐 + 截面贴片，不用 GPU 裁剪平面。
- 截面位置 p 以立方体边长为单位；完全在保留侧的块正常显示，
  另一侧隐藏或半透明（透明度 0.16）；
- 被切到的块（坐标区间包含 p）叠加品红线框，并在截面平面处贴一张
  带斜剖面线的方形贴片，贴片大小与块截面一致，即肉眼看到的截面；
- 截面平面本身以半透明青色大平面示意位置。

限制：块是离散的，截面不会把块真正切成两半几何体，切到的块整块高亮、
贴片标示切口；p 停在整数（块与块之间）时没有块被切，效果等同逐层/逐列剥离。

### 视图
- 建筑平面图：俯视网格，格色 = 顶层块颜色，数字 = 该列高度。
- 主 / 左 / 俯三视图：正交投影，带颜色，取最靠观察者的块颜色。
- 视图切换不丢数据（同一份状态）。

## 性能设计（流畅）

- **共享几何/材质**：所有立方体共用预创建的 SCNBox 几何（每种颜色正常/半透明/
  被切高亮共 30 份），材质按颜色缓存复用；底板砖、线框、截面贴片同样共享。
  块数上限 10×10×10 = 1000 块，节点数即块数，几何内存恒定，预期满格仍 60fps。
- **增量同步**：块集合变化只增删/换几何对应节点，不重建场景树；相机节点常驻。
- **截面滑杆**：拖动只做逐块 isHidden / opacity / 几何引用与平面位置的轻量
  属性更新，位置量化到 0.05 合并重复更新，不重建节点。
- **渲染档位**：关阴影、关抗锯齿、目标 60fps、非连续渲染（静止不重绘）；
  旋转缩放走 SceneKit 原生相机控制（GPU 变换）。
- **2D 视图**：平面图/三视图用 Canvas 一次绘制，数据变化才重绘，
  不建大量子视图。
- **状态隔离**：3D 视图用 UIViewRepresentable 隔离，SwiftUI 状态变化只触发
  updateUIView 的增量同步，不全视图频繁刷新。

## UI 设计

- iOS 原生设计语言：毛玻璃工具栏/面板（.ultraThinMaterial）、大圆角卡片、
  SF Symbols 图标、系统字体层级、深浅色模式自适应（系统语义色）。
- 调色板大圆点、截面滑杆、模式按钮触控区 ≥44pt；选中态明确高亮 +
  spring 轻微缩放动画；视图切换/面板收起有过渡动画。
- 配色克制：中性底 + 系统蓝强调 + 品红仅用于截面，无花哨渐变。
- 面板有可见关闭按钮（右上角 ✕），顶栏可重新打开；iPhone 竖屏底部面板，
  iPad 横屏右侧分栏。

## 本地编译（有 Mac 时）

```bash
brew install xcodegen
xcodegen generate
open CubelingPlus.xcodeproj
```

Xcode 里选自己的 Team 签名即可真机运行；或命令行无签名编译：

```bash
xcodebuild -project CubelingPlus.xcodeproj -scheme CubelingPlus \
  -configuration Release -sdk iphoneos -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO build
```

## CI 出未签名 IPA

`.github/workflows/build-ipa.yml`：push 到 main/master 或手动
workflow_dispatch 触发 → macos-14 runner → xcodegen 生成工程 →
xcodebuild 无签名编译 → 打包 `Payload/` 成 `CubelingPlus-unsigned.ipa` →
upload-artifact。在 GitHub 仓库 Actions 页下载 artifact 即得 IPA。

## 签名安装（未签名 IPA）

未签名 IPA 不能直接安装，需用自己的 Apple ID 签名后装：
- 全能签 / SideStore / AltStore 类工具导入 `CubelingPlus-unsigned.ipa`，
  用自己的 Apple ID 签名安装；
- 免费 Apple ID 签名约 7 天过期，需重新签（SideStore/AltStore 可自动续签）；
- 付费开发者账号签名有效期更长。

## 已知限制

- 截面为离散块级（见上），非真实几何切割。
- 本工程在 Linux 上编写，未经 Xcode 编译验证；首次 CI 构建如有报错，
  按日志修（常见为 XcodeGen 版本差异）。
- 无第三方依赖；图标为程序绘制的 1024 单图，Xcode 自动缩放各尺寸。

CI 打包：推送到 main 后 GitHub Actions 自动构建未签名 IPA（artifact: CubelingPlus-unsigned-ipa）。重试计数：5（2026-12-26，前 4 次均因 runner 容量/下线未进入编译阶段；第 4 次为三机器池竞速，仍未抢到 runner）。
