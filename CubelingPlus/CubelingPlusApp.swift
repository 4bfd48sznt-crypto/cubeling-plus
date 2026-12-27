import SwiftUI

@main
struct CubelingPlusApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

/// v9.2 启动最小化：首帧只上启动画面，下一轮 runloop 再创建
/// StructureStore（读存档）与主界面，避免启动即黑屏闪退/看门狗。
struct RootView: View {
    @State private var store: StructureStore?

    var body: some View {
        Group {
            if let store {
                ContentView(store: store)
            } else {
                ZStack {
                    Color(uiColor: .systemGroupedBackground).ignoresSafeArea()
                    VStack(spacing: 14) {
                        Image(systemName: "cube.transparent")
                            .font(.system(size: 44, weight: .medium))
                            .foregroundStyle(Color.orange)
                        Text("立方截面")
                            .font(.title3.weight(.semibold))
                        ProgressView()
                    }
                }
            }
        }
        .onAppear {
            guard store == nil else { return }
            DispatchQueue.main.async {
                store = StructureStore()
            }
        }
    }
}
