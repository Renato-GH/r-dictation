import AppKit
import SwiftUI

// MARK: - Settings Window Controller
// 用于控制设置窗口的初始大小
@MainActor
final class SettingsWindowController: NSObject, Sendable {
    static let shared = SettingsWindowController()
    private var hasConfiguredWindow = false

    func configureWindow(_ window: NSWindow) {
        guard !hasConfiguredWindow else { return }

        // 设置窗口的固定大小
        let targetSize = NSSize(width: 350, height: 450)
        window.setContentSize(targetSize)

        // 禁止调整大小
        window.styleMask.remove(.resizable)

        // 设置最小和最大大小
        window.contentMinSize = NSSize(width: 350, height: 200)
        window.contentMaxSize = NSSize(width: 350, height: 10000)

        hasConfiguredWindow = true
    }
}

@main
struct RASRDictationApp: App {
    @StateObject private var appModel = AppModel()

    @MainActor
    init() {
        DispatchQueue.main.async {
            let app = NSApplication.shared
            _ = app.setActivationPolicy(.regular)
            app.activate(ignoringOtherApps: true)
        }
    }

    var body: some Scene {
        Window("R_ASR-Dictation", id: "main") {
            ContentView()
                .environmentObject(appModel.hotwordsStore)
                .environmentObject(appModel.diagnosticsStore)
                .environmentObject(appModel.historyStore)
                .environmentObject(appModel.dictationController)
                .environmentObject(appModel.enhancementCoordinator)
        }

        Window(String(localized: "dashboard.title"), id: "dashboard") {
            DashboardView()
                .environmentObject(appModel.historyStore)
        }

        WindowGroup("History Details", for: String.self) { $recordID in
            if let record = appModel.historyStore.records.first(where: { $0.id == recordID }) {
                HistoryDetailView(record: record)
            } else {
                Text("This record was deleted").padding()
            }
        }

        Window("Text Enhancement", id: "enhancementReview") {
            TextEnhancementReviewWindow()
                .environmentObject(appModel.enhancementCoordinator)
        }

        Window("Rewrite Instructions", id: "rewriteInstruction") {
            RewriteInstructionWindow()
                .environmentObject(appModel.hotwordsStore)
                .environmentObject(appModel.enhancementCoordinator)
        }

        Window("Manage Hotwords", id: "hotwordsManager") {
            HotwordsManagerWindow()
                .environmentObject(appModel.hotwordsStore)
        }

        Settings {
            SettingsView()
                .environmentObject(appModel.hotwordsStore)
                .environmentObject(appModel.diagnosticsStore)
                .frame(width: 350)  // 设置固定宽度
                .background(WindowConfigurator())
        }

        MenuBarExtra {
            MenuBarContentView()
                .environmentObject(appModel.historyStore)
                .environmentObject(appModel.dictationController)
        } label: {
            MenuBarStatusIcon(dictation: appModel.dictationController)
        }
    }
}

/// App.body 只订阅 AppModel（无 @Published），读不到 DictationController 的变化；
/// 图标须由直接观察 controller 的视图渲染，才会随录音状态刷新
private struct MenuBarStatusIcon: View {
    @ObservedObject var dictation: DictationController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(systemName: symbolName)
            .symbolRenderingMode(.hierarchical)
            .symbolEffect(
                .pulse,
                options: .repeating.speed(0.75),
                isActive: dictation.status == .recording
            )
            // 图标视图在整个运行期常驻，由它代控制器打开主窗口
            .onChange(of: dictation.mainWindowOpenRequest) {
                openWindow(id: "main")
            }
    }

    private var symbolName: String {
        switch dictation.status {
        case .recording:
            "mic.fill"
        case .uploading, .recognizing, .buffering, .finishing, .polishing, .waitingDecision:
            "waveform"
        case .failed:
            "exclamationmark.triangle"
        default:
            "mic"
        }
    }
}

// 用于在窗口显示时配置窗口属性
private struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        // 延迟到下一个 runloop，确保窗口已完全初始化
        DispatchQueue.main.async { [weak view] in
            guard let view = view, let window = view.window else { return }
            SettingsWindowController.shared.configureWindow(window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
