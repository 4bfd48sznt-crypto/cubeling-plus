# 立方截面 CubelingPlus v2

类似 Cubeling 的立方体搭建教育 app，SwiftUI + SceneKit 原生实现，无第三方依赖。
iOS 16+，iPhone / iPad 通用（iPad 优先适配）。Bundle ID：`com.haoxiang.cubelingplus`

## 功能
- **精致建模**：方块几乎无缝贴合（边长 0.99/间距 1.0）、小倒角、面纹理细描边
- **防误触**：默认查看模式只旋转缩放；添加/删除/上色/选截面点显式切换
- **自由截面**：三点定面、两点定面（转角+平行移动）、常规平面；
  后方实体保留、前方框架透明、截面多边形橙红填充（真实平面-立方体求交）
- **立体拼合**：多多面体对象，锁定后不可增删，各自 90° 旋转/翻转/平移/任意角度
- **图形库**：12 种考公常见立体一键载入
- **拍照生成**：相机/相册端侧分析轮廓明暗生成方块立体（近似，可手动修正）
- 颜色调色板、撤销/重做、自动保存（v1 存档自动迁移）、平面图/三视图

详见 V2-NOTES.md。

## 打包
- Codemagic：根目录 `codemagic.yaml`，工作流 iOS Unsigned IPA（Mac mini M2）
- GitHub Actions：`.github/workflows/build-ipa.yml`（三机器池竞速）
- 图标由 `Scripts/generate_icon.py` 在 CI 生成
- 产物为未签名 IPA，需用自己的 Apple ID 签名安装（约 7 天重签）
