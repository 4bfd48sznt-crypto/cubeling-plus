import SwiftUI
import UIKit

// MARK: - 相机/相册选择（系统 UIImagePickerController，无第三方依赖）

struct ImagePicker: UIViewControllerRepresentable {
    enum Source { case camera, photoLibrary }
    var source: Source
    var onPick: (UIImage?) -> Void
    @Environment(\.presentationMode) private var presentationMode

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.delegate = context.coordinator
        picker.allowsEditing = false
        switch source {
        case .camera:
            picker.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        case .photoLibrary:
            picker.sourceType = .photoLibrary
        }
        return picker
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: ImagePicker
        init(parent: ImagePicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            let image = info[.originalImage] as? UIImage
            parent.presentationMode.wrappedValue.dismiss()
            parent.onPick(image)
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.presentationMode.wrappedValue.dismiss()
            parent.onPick(nil)
        }
    }

    static var cameraAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
    }
}

// MARK: - 端侧图片体素化
//
// 算法（真实运行，无服务器）：
// 1. 把照片缩采样到 W×H 网格像素（CGContext 绘制，顺带修正方向）；
// 2. 取四角平均色估计背景，像素与背景的色距 > 阈值判为前景（可反转、可调灵敏度）；
// 3. 生成方式二选一：
//    - 直立轮廓：x=列、y=行（上下翻正），前景像素沿 z 拉伸，
//      拉伸深度由像素明暗决定（越暗越厚），颜色取原像素最接近的调色板色；
//    - 平面浮雕：x=列、z=行，前景像素向上叠高，高度由明暗决定。
// 这是近似生成：复杂背景/阴影会干扰轮廓，生成后可用添加/删除模式手动修正。

enum VoxelStyle: String, CaseIterable, Identifiable {
    case upright = "直立轮廓"
    case relief = "平面浮雕"
    var id: String { rawValue }
}

enum PhotoVoxelizer {
    struct Params {
        var resolution: Int = 24      // 网格宽（格）
        var maxDepth: Int = 4         // 最大拉伸深度/高度（块）
        var threshold: Double = 0.18  // 前景判定色距阈值
        var invert: Bool = false
        var style: VoxelStyle = .upright
    }

    static func voxelize(image: UIImage, params: Params) -> [CubeBlock] {
        let width = max(8, min(32, params.resolution))
        let aspect = image.size.height / max(image.size.width, 1)
        let height = max(8, min(32, Int((Double(width) * Double(aspect)).rounded())))

        guard let pixels = samplePixels(image: image, width: width, height: height) else {
            return []
        }
        // 背景色：四角平均
        let corners = [pixels[0], pixels[width - 1],
                       pixels[(height - 1) * width], pixels[height * width - 1]]
        let bg = (
            r: corners.map { $0.r }.reduce(0, +) / 4,
            g: corners.map { $0.g }.reduce(0, +) / 4,
            b: corners.map { $0.b }.reduce(0, +) / 4
        )

        var blocks: [CubeBlock] = []
        for row in 0..<height {
            for col in 0..<width {
                let p = pixels[row * width + col]
                let dist = sqrt(pow(p.r - bg.r, 2) + pow(p.g - bg.g, 2) + pow(p.b - bg.b, 2))
                var isForeground = p.a > 0.5 && dist > params.threshold
                if params.invert { isForeground = p.a > 0.5 && !isForeground }
                guard isForeground else { continue }

                let luminance = 0.299 * p.r + 0.587 * p.g + 0.114 * p.b
                let depth = 1 + Int(((1 - luminance) * Double(max(1, params.maxDepth - 1))).rounded())
                let color = Palette.nearestIndex(r: p.r, g: p.g, b: p.b)

                switch params.style {
                case .upright:
                    let y = height - 1 - row
                    for d in 0..<depth {
                        blocks.append(CubeBlock(x: col, y: y, z: d, colorIndex: color))
                    }
                case .relief:
                    for d in 0..<depth {
                        blocks.append(CubeBlock(x: col, y: d, z: row, colorIndex: color))
                    }
                }
                if blocks.count > 2500 { return blocks }
            }
        }
        return blocks
    }

    private struct Pixel { var r, g, b, a: Double }

    /// 把图片绘制到 width×height 的 RGBA 缓冲并读出像素（0~1）
    private static func samplePixels(image: UIImage, width: Int, height: Int) -> [Pixel]? {
        let bytesPerPixel = 4
        var data = [UInt8](repeating: 0, count: width * height * bytesPerPixel)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &data,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * bytesPerPixel,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // 先按方向摆正再绘制
        let normalized = normalizedImage(image)
        guard let cgImage = normalized.cgImage else { return nil }
        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        // CGContext 原点在左下，读出时上下翻正
        var pixels: [Pixel] = []
        pixels.reserveCapacity(width * height)
        for row in 0..<height {
            let srcRow = height - 1 - row
            for col in 0..<width {
                let i = (srcRow * width + col) * bytesPerPixel
                let a = Double(data[i + 3]) / 255
                if a > 0.01 {
                    pixels.append(Pixel(r: Double(data[i]) / 255 / a,
                                        g: Double(data[i + 1]) / 255 / a,
                                        b: Double(data[i + 2]) / 255 / a,
                                        a: a))
                } else {
                    pixels.append(Pixel(r: 0, g: 0, b: 0, a: 0))
                }
            }
        }
        return pixels
    }

    private static func normalizedImage(_ image: UIImage) -> UIImage {
        if image.imageOrientation == .up { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }
}
