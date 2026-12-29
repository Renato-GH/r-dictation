import AppKit
import AVFoundation
import Carbon
import Combine
import SwiftUI

// MARK: - UI Components Breakdown
private extension ContentView {
    /// 主界面统一的文字按钮样式
    func barButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(uiFont)
        }
        .pointingHandCursor()
        .buttonStyle(.bordered)
    }

    var isBusy: Bool {
        dictation.isMicrophoneActive || dictation.isFileTranscriptionActive
    }

    var isTextEmpty: Bool {
        dictation.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: 工具栏：功能切换居中，窗口级入口靠右

    @ToolbarContentBuilder
    var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("Mode", selection: $panelMode) {
                ForEach(MainPanelMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            // 任务进行中不允许切走，否则「结束／停止」会被藏起来
            .disabled(isBusy)
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Toggle(isOn: $windowAlwaysOnTopEnabled) {
                Label("Keep Window on Top", systemImage: windowAlwaysOnTopEnabled ? "pin.fill" : "pin")
            }
            .help(windowAlwaysOnTopEnabled ? "Don’t Keep Window on Top" : "Keep Window on Top")

            Button(action: { openWindow(id: "dashboard") }) {
                Label("Open Dashboard", systemImage: "chart.bar")
            }
            .help("Open Dashboard")

            Button(action: {
                settingsSelectedTabRaw = SettingsTab.dictation.rawValue
                openSettings()
            }) {
                Label("Open Settings", systemImage: "gearshape")
            }
            .help("Open Settings")
        }
    }

    // MARK: 控制区：第一行随功能切换，第二行的输出选项两种功能共用

    @ViewBuilder
    var controlPanelView: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: LayoutConstants.barItemSpacing) {
                HStack(spacing: LayoutConstants.barItemSpacing) {
                    switch panelMode {
                    case .dictation: dictationControls
                    case .file: fileControls
                    }
                    Spacer(minLength: LayoutConstants.barItemSpacing)
                    statusView
                }
                outputOptionsView
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    var dictationControls: some View {
        if dictation.status == .waitingDecision {
            barButton("Continue") {
                Task { await dictation.resolveFailureDecision(.continueSkipSegment) }
            }
            .help("Skip the failed segment and go on with the rest of the recording")
            barButton("Stop") {
                Task { await dictation.resolveFailureDecision(.stop) }
            }
        } else if dictation.isMicrophoneActive {
            // 「收尾中」不能禁用：不可重试的错误点「继续」后状态已是收尾中，但仍在录音，要靠它结束
            barButton("End Dictation") { dictation.stopMicrophoneDictation() }
                .disabled(dictation.status == .polishing)
            barButton("Stop") { dictation.terminateMicrophoneDictation() }
                .help("Stop this dictation right away, without waiting")
        } else {
            barButton("Start Dictation") { dictation.startMicrophoneDictation() }
                .disabled(isBusy)
            Text(hotkeyDisplayText)
                .foregroundStyle(.secondary)
                .font(uiFont)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    var fileControls: some View {
        if dictation.isFileTranscriptionActive {
            barButton("Stop") { stopTranscription() }
                .disabled(transcriptionTask == nil)
        } else {
            barButton("Choose Audio") { isFileSelectionSheetPresented = true }
            barButton("Transcribe") { startTranscription() }
                .disabled(selectedFileURLs.isEmpty || isBusy)
            selectedFilesLabel
        }
    }

    @ViewBuilder
    var selectedFilesLabel: some View {
        Group {
            if selectedFileURLs.isEmpty {
                Text("None")
                    .foregroundStyle(.secondary)
            } else if selectedFileURLs.count == 1 {
                Text(selectedFileURLs[0].lastPathComponent)
                    .help(selectedFileURLs[0].lastPathComponent)
            } else {
                Button("\(selectedFileURLs.count) files selected") { isFileSelectionSheetPresented = true }
                    .buttonStyle(.link)
                    .pointingHandCursor()
            }
        }
        .font(uiFont)
        .lineLimit(1)
        .truncationMode(.middle)
    }

    @ViewBuilder
    var statusView: some View {
        HStack(spacing: LayoutConstants.barItemSpacing) {
            if let micInfoText = dictation.micInfoText {
                Text(micInfoText)
                    .foregroundStyle(.secondary)
                    .font(uiFont)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(micInfoText)
            }
            HStack(spacing: LayoutConstants.barItemSpacing) {
                StatusIndicatorSymbol(
                    systemName: statusSymbolName,
                    color: statusSymbolColor,
                    isPulsing: appearanceStatusAnimationEnabled && dictation.status == .recording
                )
                Text(dictation.status.text)
                    .fontWeight(.semibold)
            }
            .font(uiFont)
            .fixedSize()
        }
    }

    @ViewBuilder
    var outputOptionsView: some View {
        HStack(spacing: LayoutConstants.barItemSpacing) {
            Picker("Output Style", selection: $styleMode) {
                ForEach(DictationStyleMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
            .disabled(isBusy)

            if styleMode == .polished {
                Picker("Preset", selection: $preset) {
                    ForEach(PolishedPreset.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .disabled(isBusy)

                Text(DictationRoute.resolve(mode: styleMode, preset: preset, strategy: strategy,
                                            model: selectedASRModel) == .native ? "Built-in clean-up" : "Text model")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: LayoutConstants.barItemSpacing)

            Toggle("Hotwords", isOn: $hotwordsStore.isEnabled)
                .fixedSize()
            Picker("Hotword Set", selection: $hotwordsStore.selectedSetName) {
                ForEach(hotwordsStore.allSetNames, id: \.self) { name in
                    Text(name).tag(name)
                }
            }
            .labelsHidden()
            .frame(maxWidth: LayoutConstants.hotwordsPickerMaxWidth)
            .fixedSize()
        }
        .font(uiFont)
    }

    // MARK: 提示区：只在有错误或正在校对/改写时出现

    @ViewBuilder
    var messageView: some View {
        if let enhancementRunningText {
            HStack(spacing: LayoutConstants.barItemSpacing) {
                ProgressView()
                    .controlSize(.small)
                Text(enhancementRunningText)
                    .foregroundStyle(.secondary)
                    .font(uiFont)
            }
        }

        if let errorMessage = dictation.errorMessage {
            // 按钮放在文字下方：权限提示较长，并排会把处理步骤截掉
            errorText(errorMessage)
            if let pane = dictation.permissionIssue {
                barButton("Allow \(pane.title)") { pane.requestAuthorization() }
            }
            if let unappliedPolish = dictation.unappliedPolish {
                barButton("Copy Polished Text") { PasteService.copyToPasteboard(unappliedPolish) }
            }
        }

        if let enhancementErrorMessage {
            errorText(enhancementErrorMessage)
        }
    }

    /// 不用 .textSelection：可选中文字由独立的 AppKit 视图承载，主窗口关闭后重新打开时
    /// 偶发上下颠倒（已复现，内容更新后才恢复），改由右键菜单复制。
    /// 行数须设上限：不限行数会抬高窗口的最小高度，出错时把窗口撑大
    func errorText(_ message: String) -> some View {
        Text(message)
            .foregroundStyle(.red)
            .font(uiFont)
            .lineLimit(LayoutConstants.messageLineLimit)
            .help(message)
            .contextMenu {
                Button("Copy") { PasteService.copyToPasteboard(message) }
            }
    }

    // MARK: 编辑区

    @ViewBuilder
    var editorView: some View {
        AutoScrollingTextEditor(
            text: Binding(get: { dictation.text }, set: { dictation.text = $0 }),
            selectedRange: $selectedEditorRange,
            font: NSFont.systemFont(ofSize: effectiveEditorFontPointSize),
            undoManager: editorUndoManager
        )
        .textSelection(.enabled)
        .focused($isEditorFocused)
        .frame(maxWidth: .infinity, minHeight: 200)
        .clipShape(RoundedRectangle(cornerRadius: LayoutConstants.editorBorderCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: LayoutConstants.editorBorderCornerRadius, style: .continuous)
                .stroke(Color(nsColor: .separatorColor))
        )
    }

    // MARK: 底栏：左侧处理文字，右下角固定为「复制」；临时出现的原话按钮不推动其他按钮

    @ViewBuilder
    var editorActionBar: some View {
        HStack(spacing: LayoutConstants.barItemSpacing) {
            barButton("Proofread") { startProofread() }
                .disabled(isEnhancementRunning || isTextEmpty)
            barButton("Rewrite") { prepareRewrite() }
                .disabled(isEnhancementRunning || isTextEmpty)

            if let snapshot = dictation.lastPolishedSession {
                Divider()
                barButton("Restore Verbatim") { dictation.restoreLastPolishedSession() }
                barButton("Copy Verbatim") { PasteService.copyToPasteboard(snapshot.rawText) }
            }

            Spacer(minLength: LayoutConstants.barItemSpacing)

            barButton("Copy") { PasteService.copyToPasteboard(dictation.text) }
                .disabled(isTextEmpty)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    var backgroundView: some View {
        ZStack {
            if appearanceNativePolishEnabled {
                Rectangle()
                    .fill(.regularMaterial)
            }
            WindowAccessor { window in
                resolvedWindow = window
                // windowClampObserver.attach(to: window)
                applyWindowPreferences()
                // requestClampWindow()
            }
        }
    }

    @ViewBuilder
    var overlayView: some View {
        if appearanceMagicBorderEnabled {
            MagicGlowBorderFrame()
                .id(windowLevelChangeID) // 强制在窗口层级变化时重新渲染
                .ignoresSafeArea()
        }
    }
}

private enum MainPanelMode: CaseIterable {
    case dictation, file

    var title: LocalizedStringKey {
        switch self {
        case .dictation: "Live Dictation"
        case .file: "Audio File Transcription"
        }
    }
}

private enum DynamicTypeChoice: String, CaseIterable, Identifiable {
    case xSmall
    case small
    case medium
    case large
    case xLarge
    case xxLarge
    case xxxLarge

    var id: String { rawValue }

    var title: String {
        switch self {
        case .xSmall: String(localized: "Extra Small")
        case .small: String(localized: "Small")
        case .medium: String(localized: "Medium")
        case .large: String(localized: "Large")
        case .xLarge: String(localized: "Extra Large")
        case .xxLarge: String(localized: "2X Large")
        case .xxxLarge: String(localized: "3X Large")
        }
    }

    var dynamicTypeSize: DynamicTypeSize {
        switch self {
        case .xSmall: .xSmall
        case .small: .small
        case .medium: .medium
        case .large: .large
        case .xLarge: .xLarge
        case .xxLarge: .xxLarge
        case .xxxLarge: .xxxLarge
        }
    }
}

struct ContentView: View {
    @State private var panelMode: MainPanelMode = .dictation
    @State private var selectedFileURLs: [URL] = [] // 改为数组
    @State private var isFileSelectionSheetPresented = false
    @State private var transcriptionTask: Task<Void, Never>?
    /// 当前文件转写任务的代号：停止后立刻重新开始时，旧任务异步收尾不能清掉新任务的句柄
    @State private var transcriptionRunID: UUID?
    @State private var apiKeyStatusText: String = String(localized: "No API key")
    @FocusState private var isEditorFocused: Bool
    @State private var selectedEditorRange: NSRange = NSRange(location: 0, length: 0)
    @State private var enhancementErrorMessage: String?
    
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @Environment(\.undoManager) private var editorUndoManager
    @EnvironmentObject var hotwordsStore: HotwordsStore
    @EnvironmentObject var diagnosticsStore: DiagnosticsStore
    @EnvironmentObject var historyStore: TranscriptionHistoryStore
    @EnvironmentObject var dictation: DictationController
    @EnvironmentObject var enhancementCoordinator: TextEnhancementCoordinator
    @AppStorage("settingsSelectedTab") private var settingsSelectedTabRaw: String = SettingsTab.general.rawValue
    
    @AppStorage("windowAlwaysOnTopEnabled") private var windowAlwaysOnTopEnabled: Bool = false
    @State private var windowLevelChangeID: UUID = UUID() // 用于强制重新渲染遮罩

    @AppStorage("uiFontPointSize") private var uiFontPointSize: Double = 0
    @AppStorage("editorFontPointSize") private var editorFontPointSize: Double = 0

    @State private var uiFontPointSizeText: String = ""
    @State private var editorFontPointSizeText: String = ""

    @AppStorage("dictationStyleMode") private var styleMode: DictationStyleMode = .verbatim
    @AppStorage("polishedPreset") private var preset: PolishedPreset = .general
    @AppStorage("polishedStrategy") private var strategy: PolishedStrategy = .auto
    @AppStorage("selectedASRModel") private var selectedASRModel = APIProvider.selectedASRModel
    @AppStorage("useStreamMode") private var useStreamMode: Bool = true
    @AppStorage("smartOptionKeyEnabled") private var smartOptionKeyEnabled: Bool = true
    @AppStorage("smartModifierKey") private var smartModifierKeyRaw: String = SmartModifierKey.optionAny.rawValue
    @State private var resolvedWindow: NSWindow?
    
    // Settings state removed

    @AppStorage("debugNetworkFailureSimulationEnabled") private var debugNetworkFailureSimulationEnabled: Bool = false
    @AppStorage("debugNetworkFailureSimulationProbability") private var debugNetworkFailureSimulationProbability: Double = 0.0
    @State private var debugDropConnectionOnce: Bool = false

    @AppStorage("appearanceNativePolishEnabled") private var appearanceNativePolishEnabled: Bool = true
    @AppStorage("appearanceStatusAnimationEnabled") private var appearanceStatusAnimationEnabled: Bool = true
    @AppStorage("appearanceMagicBorderEnabled") private var appearanceMagicBorderEnabled: Bool = false

    
    

    private var smartModifierKey: SmartModifierKey {
        SmartModifierKey(rawValue: smartModifierKeyRaw) ?? .optionAny
    }

    private static let fontPointSizeFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.generatesDecimalNumbers = false
        formatter.maximumFractionDigits = 0
        return formatter
    }()

    // 统一的字体计算属性，避免多处重复计算
    private var uiFont: Font {
        .system(size: effectiveUIFontPointSize)
    }

    private var effectiveUIFontPointSize: CGFloat {
        // 如果 uiFontPointSize 为 0，则使用系统默认字号 (NSFont.systemFontSize，通常为 13)
        // 否则使用用户设置的值
        let size = uiFontPointSize > 0 ? uiFontPointSize : Double(NSFont.systemFontSize)
        return CGFloat(size)
    }

    private var effectiveEditorFontPointSize: CGFloat {
        let size = editorFontPointSize > 0 ? editorFontPointSize : Double(NSFont.systemFontSize)
        return CGFloat(size)
    }

    private var hotkeyDisplayText: String {
        if smartOptionKeyEnabled {
            return String(localized: "Double-tap \(smartModifierKey.title)")
        } else {
            return String(localized: "Shortcut off")
        }
    }

    private var enhancementRunningText: String? {
        if let mode = enhancementCoordinator.runningMode {
            return mode == .proofread ? String(localized: "Proofreading…") : String(localized: "Rewriting…")
        }
        if enhancementCoordinator.state?.isRegenerating == true {
            return String(localized: "Regenerating…")
        }
        if enhancementCoordinator.state?.isGenerating == true {
            return String(localized: "Generating…")
        }
        return nil
    }

    private var isEnhancementRunning: Bool {
        enhancementCoordinator.runningMode != nil
            || enhancementCoordinator.state?.isGenerating == true
            || enhancementCoordinator.state?.isRegenerating == true
    }

    private var statusSymbolName: String {
        switch dictation.status {
        case .idle:
            "circle"
        case .ready:
            "checkmark.circle"
        case .recording:
            "mic.fill"
        case .uploading:
            "arrow.up.circle"
        case .recognizing:
            "waveform"
        case .buffering:
            "arrow.clockwise"
        case .polishing:
            "text.badge.checkmark"
        case .finishing:
            "hourglass"
        case .waitingDecision:
            "exclamationmark.triangle"
        case .done:
            "checkmark.seal.fill"
        case .failed:
            "xmark.octagon.fill"
        }
    }

    private var statusSymbolColor: Color {
        switch dictation.status {
        case .recording:
            .green
        case .uploading, .recognizing, .buffering, .finishing, .polishing:
            .orange
        case .waitingDecision:
            .yellow
        case .failed:
            .red
        default:
            .secondary
        }
    }

    // 外观预设已移除，保留原生高级感作为默认行为

    // 统一的环境字体修饰符，确保所有子视图都能接收到字体设置
    private func withUnifiedFont<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .font(uiFont) // 直接应用字体修饰符
            .environment(\.font, uiFont) // 注入环境变量，确保深层视图（如 Text）能接收到
    }

    var body: some View {
        withUnifiedFont {
            VStack(alignment: .leading, spacing: LayoutConstants.sectionSpacing) {
                controlPanelView
                messageView
                editorView
                editorActionBar

                Text("Transcripts and rewrites are AI-generated and can be wrong")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        .padding()
        .padding(appearanceMagicBorderEnabled ? LayoutConstants.magicBorderExtraPadding : 0)
        .tint(.accentColor)
        // .font 和 .environment(\.font) 已经移到最外层 withUnifiedFont 中
        .simultaneousGesture(
            TapGesture().onEnded {
                NSApp.activate(ignoringOtherApps: true)
                isEditorFocused = true
            }
        )
        .background(
            ZStack {
                if appearanceNativePolishEnabled {
                    Rectangle()
                        .fill(.regularMaterial)
                }
                WindowAccessor { window in
                    resolvedWindow = window
                    // windowClampObserver.attach(to: window)
                    applyWindowPreferences()
                    // requestClampWindow()
                }
            }
        )
        .overlay {
            if appearanceMagicBorderEnabled {
                MagicGlowBorderFrame()
                    .id(windowLevelChangeID) // 强制在窗口层级变化时重新渲染
                    .ignoresSafeArea()
            }
        }
        // .onChange(of: appearanceMagicBorderEnabled) { _ in
        //     requestClampWindow()
        // }
        .onChange(of: windowAlwaysOnTopEnabled) {
            // 同步更新 UUID 以触发 UI 刷新，异步应用窗口设置避免阻塞
            windowLevelChangeID = UUID()
            Task { @MainActor in
                applyWindowPreferences()
            }
        }
        // .onChange(of: isSettingsExpanded) { _ in
        //     requestClampWindow()
        // }
        // .onChange(of: isAppearanceExpanded) { _ in
        //     requestClampWindow()
        // }
        // .onChange(of: isParametersExpanded) { _ in
        //     requestClampWindow()
        // }
        .toolbar { toolbarContent }
        // 标题隐藏后功能切换才能居中；窗口名仍用于「窗口」菜单
        .toolbar(removing: .title)
        .onChange(of: dictation.isMicrophoneActive) { showActivePanel() }
        .sheet(isPresented: $isFileSelectionSheetPresented) {
            FileSelectionView(selectedURLs: $selectedFileURLs)
        }
        .onDisappear {
            dictation.isMainWindowOpen = false
            stopTranscription()
        }
        .onAppear {
            dictation.isMainWindowOpen = true
            // 主窗口关闭时开始听写会先开始、再开窗，此时收不到 onChange
            showActivePanel()
            if uiFontPointSize <= 0 { uiFontPointSize = Double(NSFont.systemFontSize) }
            if editorFontPointSize <= 0 { editorFontPointSize = Double(NSFont.systemFontSize) }
            if uiFontPointSizeText.isEmpty { uiFontPointSizeText = String(Int(effectiveUIFontPointSize.rounded())) }
            if editorFontPointSizeText.isEmpty { editorFontPointSizeText = String(Int(effectiveEditorFontPointSize.rounded())) }
            refreshAPIKeyStatusText()
            DispatchQueue.main.async { isEditorFocused = true }
        }
        .onChange(of: uiFontPointSizeText) {
            if let parsed = parseFontPointSize(from: uiFontPointSizeText) {
                uiFontPointSize = Double(parsed)
            }
        }
        .onChange(of: editorFontPointSizeText) {
            if let parsed = parseFontPointSize(from: editorFontPointSizeText) {
                editorFontPointSize = Double(parsed)
            }
        }
        .onChange(of: enhancementCoordinator.pendingCursorLocation) { _, newValue in
            guard let location = newValue else { return }
            selectedEditorRange = NSRange(location: location, length: 0)
            enhancementCoordinator.pendingCursorLocation = nil
        }
        // .onChange(of: uiFontPointSize) { _ in
        //     requestClampWindow()
        // }
        // .onChange(of: editorFontPointSize) { _ in
        //     requestClampWindow()
        // }
    }
}

    // 外观预设功能已移除，用户可直接控制各个开关

    // 移除窗口约束相关逻辑
    // private func requestClampWindow() { ... }
    // private func clampWindowToVisibleFrame() { ... }
    // private static func clamp(window: NSWindow) { ... }
    // private final class WindowClampObserver: NSObject { ... }

    /// 任务进行中切换被禁用，必须停在对应面板才看得到「结束／停止」；
    /// 快捷键和菜单栏随时可能开始听写
    private func showActivePanel() {
        if dictation.isMicrophoneActive {
            panelMode = .dictation
        } else if dictation.isFileTranscriptionActive {
            panelMode = .file
        }
    }

    private func applyWindowPreferences() {
        guard let window = resolvedWindow else { return }
        WindowPreferences(alwaysOnTop: windowAlwaysOnTopEnabled).apply(to: window)
    }

    // 统一的字体计算属性，避免多处重复计算
    // 这里 uiFont 已经在前面定义，我们移除重复定义

    private func fileSizeBytes(url: URL) -> Int? {
        do {
            return Int(exactly: try fileByteSize(for: url))
        } catch {
            return nil
        }
    }

    private func startTranscription() {
        guard transcriptionTask == nil, !dictation.isFileTranscriptionActive, !dictation.isMicrophoneActive else { return }
        dictation.errorMessage = nil
        dictation.permissionIssue = nil
        dictation.unappliedPolish = nil
        diagnosticsStore.clear()

        if selectedFileURLs.isEmpty {
            dictation.status = .failed
            dictation.errorMessage = String(localized: "Choose at least one audio file first")
            return
        }

        let client: TranscriptionProvider
        do {
            client = try ProviderFactory.makeTranscriptionProvider(model: APIProvider.selectedASRModel)
        } catch {
            dictation.status = .failed
            dictation.errorMessage = error.localizedDescription
            settingsSelectedTabRaw = SettingsTab.account.rawValue
            openSettings()
            return
        }

        let filePolicy = ASRAudioFilePolicy.policy(for: client.provider)
        dictation.status = .uploading

        let route = DictationRoute.configured(for: client.modelName)
        let insertionMode = InsertionMode(rawValue: UserDefaults.standard.string(forKey: "insertionMode") ?? "") ?? .app
        let files = selectedFileURLs
        dictation.isFileTranscriptionActive = true
        let runID = UUID()
        transcriptionRunID = runID
        transcriptionTask = Task {
            defer {
                if transcriptionRunID == runID {
                    transcriptionTask = nil
                    transcriptionRunID = nil
                    dictation.micInfoText = nil
                }
                dictation.isFileTranscriptionActive = false
            }

            let simulation = await MainActor.run {
                TranscriptionClient.Simulation(isEnabled: debugNetworkFailureSimulationEnabled, failureProbability: debugNetworkFailureSimulationProbability)
            }
            await sharedUpdateSimulation(simulation)

            let hotwords = await MainActor.run { hotwordsStore.isEnabled ? hotwordsStore.selectedWords() : [] }

            var batchFailed = false
            
            for (index, fileURL) in files.enumerated() {
                if Task.isCancelled { break }
                
                let fileName = fileURL.lastPathComponent
                let sizeBytes = fileSizeBytes(url: fileURL)
                let output = ActiveSession(insertionMode: insertionMode, route: route)
                dictation.anchorInEditor(output)
                var fileOutcome: TranscriptionRecord.Outcome = .success
                var fileError: String?
                
                await MainActor.run {
                    dictation.status = .recognizing
                    dictation.micInfoText = String(localized: "Preparing file \(index + 1) of \(files.count): \(fileName)")
                }

                // 按当前服务商策略决定直传、单文件转码或按停顿切段；段与段之间音频不重叠，文本直接顺接
                var segmentURLs: [URL] = []
                var segmentation: AudioSegmenter.Segmentation?
                defer { segmentation?.cleanup() }
                do {
                    let result = try await AudioSegmenter().prepare(fileURL: fileURL, policy: filePolicy)
                    segmentation = result
                    segmentURLs = result.segmentURLs
                } catch {
                    if Task.isCancelled { break }
                    let errorText = error.localizedDescription
                    await MainActor.run {
                        dictation.status = .failed
                        dictation.errorMessage = String(localized: "Couldn’t process \(fileName): \(errorText)")
                    }
                    fileOutcome = .failed
                    fileError = errorText
                }

                if !Task.isCancelled, fileOutcome == .success, segmentURLs.count == 1 {
                    await MainActor.run {
                        dictation.status = .recognizing
                        dictation.micInfoText = String(localized: "Transcribing file \(index + 1) of \(files.count): \(fileName)")
                    }
                }

                for (segmentIndex, segmentURL) in segmentURLs.enumerated() {
                    if Task.isCancelled || fileOutcome == .failed { break }
                    let isSegmented = segmentURLs.count > 1
                    let diagnosticSegmentIndex: Int? = isSegmented ? segmentIndex : nil
                    let segmentLabel = isSegmented ? String(localized: " (segment \(segmentIndex + 1) of \(segmentURLs.count))") : ""
                    if isSegmented {
                        await MainActor.run {
                            dictation.micInfoText = String(localized: "Transcribing file \(index + 1) of \(files.count): \(fileName + segmentLabel)")
                        }
                    }
                    var currentSegmentText = ""
                    var attempt = 0
                    var shouldFinish = false
                    // 跨重试保留的插入/确认水位：自动重试会重新收到同一段的文本，
                    // 以已插入长度为基准续传，避免重复插入编辑器与重复累计历史字数
                    var lastDisplayedTextLength = 0

                    while !shouldFinish {
                        if Task.isCancelled { break }
                        attempt += 1
                        await MainActor.run {
                            dictation.status = (attempt == 1) ? .recognizing : .buffering
                        }

                        var candidateText = ""
                        var injected = false
                        let shouldDropOnce = await MainActor.run { debugDropConnectionOnce }

                        let startedAt = Date()
                        var firstDeltaAt: Date?
                        let requestID = UUID().uuidString

                        do {
                            // 音频转写强制使用整句模式（stream=false），获得更准确的标点和内容
                            for try await event in client.streamTranscriptionEvents(fileURL: segmentURL, requestID: requestID, prompt: nil, hotwords: hotwords, useStream: false, useNativeCleanMode: route == .native) {
                                if Task.isCancelled { break }
                                switch event {
                                case .delta(let delta):
                                    if firstDeltaAt == nil {
                                        firstDeltaAt = Date()
                                    }
                                    candidateText += delta
                                    currentSegmentText = mergeKeepingExisting(existing: currentSegmentText, candidate: candidateText)

                                case .complete(let text):
                                    if firstDeltaAt == nil { firstDeltaAt = Date() }
                                    currentSegmentText = text
                                case .done:
                                    break
                                }

                                // 取消时等待立即返回，已收到的文字仍要写入，不在这里中断
                                if insertionMode == .app { await dictation.waitForEditorComposition() }
                                if currentSegmentText.count > lastDisplayedTextLength {
                                    let chunk = segmentJoinedText(String(currentSegmentText.dropFirst(lastDisplayedTextLength)),
                                                                  isSegmentStart: lastDisplayedTextLength == 0,
                                                                  previous: output.rawSessionText.last)
                                    dictation.insertTranscriptionText(chunk, into: output)
                                    lastDisplayedTextLength = currentSegmentText.count
                                }

                                if shouldDropOnce, !injected, currentSegmentText.count > 0 {
                                    injected = true
                                    await MainActor.run {
                                        debugDropConnectionOnce = false
                                    }
                                    throw URLError(.networkConnectionLost)
                                }
                            }

                            let endedAt = Date()
                            await MainActor.run {
                                diagnosticsStore.append(
                                    DictationDiagnosticEntry(
                                        id: UUID().uuidString,
                                        kind: "file",
                                        segmentIndex: diagnosticSegmentIndex,
                                        requestID: requestID,
                                        fileName: fileName,
                                        fileSizeBytes: sizeBytes,
                                        attempt: attempt,
                                        startTime: isoString(startedAt),
                                        firstDeltaTime: firstDeltaAt.map(isoString),
                                        endTime: isoString(endedAt),
                                        outcome: "success",
                                        error: nil
                                    )
                                )
                            }

                            shouldFinish = true
                        } catch {
                            if Task.isCancelled { break }
                            let retryable = sharedIsRetryableError(error)
                            let shouldAutoRetry = retryable && attempt < 30

                            let endedAt = Date()
                            let errorText = error.localizedDescription
                            await MainActor.run {
                                diagnosticsStore.append(
                                    DictationDiagnosticEntry(
                                        id: UUID().uuidString,
                                        kind: "file",
                                        segmentIndex: diagnosticSegmentIndex,
                                        requestID: requestID,
                                        fileName: fileName,
                                        fileSizeBytes: sizeBytes,
                                        attempt: attempt,
                                        startTime: isoString(startedAt),
                                        firstDeltaTime: firstDeltaAt.map(isoString),
                                        endTime: isoString(endedAt),
                                        outcome: shouldAutoRetry ? "retry" : "failed",
                                        error: errorText
                                    )
                                )
                            }

                            if shouldAutoRetry {
                                let delay = sharedRetryDelayNanoseconds(attempt: attempt)
                                try? await Task.sleep(nanoseconds: delay)
                                continue
                            } else {
                                await MainActor.run {
                                    dictation.status = .failed
                                    dictation.errorMessage = String(localized: "Couldn’t process \(fileName + segmentLabel): \(errorText)")
                                }
                                fileOutcome = .failed
                                fileError = errorText
                                shouldFinish = true
                            }
                        }
                    }
                }
                let fileEndedAt = Date()
                if fileOutcome == .success, !Task.isCancelled, let preset = route.chatPreset, !output.rawSessionText.isEmpty {
                    dictation.status = .polishing
                    do {
                        let polished = try await dictation.generatePolishedText(output.rawSessionText, preset: preset)
                        try Task.checkCancellation()
                        try await dictation.applyPolish(polished, to: output)
                    } catch {
                        fileOutcome = Task.isCancelled ? .cancelled : .failed
                        fileError = Task.isCancelled
                            ? String(localized: "Kept the verbatim text. Polishing failed: \(String(localized: "Polishing was canceled."))")
                            : DictationController.polishFailureText(error)
                    }
                }
                if Task.isCancelled { fileOutcome = .cancelled }
                if let deliveryError = await dictation.beginBufferedDelivery(for: output)?.value {
                    fileError = [fileError, deliveryError].compactMap { $0 }.joined(separator: " ")
                    fileOutcome = .failed
                }
                if let fileError { dictation.errorMessage = String(localized: "\(fileName): \(fileError)") }
                if fileOutcome == .failed { batchFailed = true }
                let record = TranscriptionRecord(
                    id: output.id, source: .file, insertionMode: insertionMode,
                    startedAt: output.startedAt, endedAt: fileEndedAt,
                    durationSeconds: max(0, fileEndedAt.timeIntervalSince(output.startedAt)),
                    wordCount: TextMetrics.wordCount(from: output.outputText), text: output.outputText,
                    rawText: output.polishedText == nil ? nil : output.rawSessionText,
                    outcome: fileOutcome, error: fileError, fileName: fileName, fileSizeBytes: sizeBytes
                )
                if record.wordCount > 0 || record.rawText != nil || record.outcome != .success {
                    historyStore.add(record)
                }
            }

            dictation.status = batchFailed ? .failed : (Task.isCancelled ? .idle : .done)
        }
    }

    private func stopTranscription() {
        transcriptionTask?.cancel()
    }

    private func refreshAPIKeyStatusText() {
        switch APIKeyResolver.peekStatus(for: APIProvider.providerForModel(APIProvider.selectedASRModel)) {
        case .keychain: apiKeyStatusText = "Keychain"
        case .keychainNeedsUnlock: apiKeyStatusText = String(localized: "Keychain (locked)")
        case .environment: apiKeyStatusText = String(localized: "Environment variable")
        case .missing: apiKeyStatusText = String(localized: "No API key")
        }
    }

    /// 切段转写的段间衔接：段首文本前，若上一段末字与本段首字都属于以空格分词的文字（英文等），补一个空格；
    /// 中文等直接顺接。previous 为本文件已插入文本的末字，文件首段为 nil
    private func segmentJoinedText(_ text: String, isSegmentStart: Bool, previous: Character?) -> String {
        guard isSegmentStart, let previous, let next = text.first else { return text }
        // U+2E80 起为 CJK 部首/汉字/假名/全角标点等，不以空格分词
        func isSpaceDelimitedScript(_ character: Character) -> Bool {
            character.unicodeScalars.allSatisfy { $0.value < 0x2E80 }
        }
        let previousNeedsSpace = !previous.isWhitespace && isSpaceDelimitedScript(previous)
        let nextNeedsSpace = (next.isLetter || next.isNumber) && isSpaceDelimitedScript(next)
        return previousNeedsSpace && nextNeedsSpace ? " " + text : text
    }

    private func prepareRewrite() {
        enhancementErrorMessage = nil
        guard let target = currentEnhancementTarget() else {
            enhancementErrorMessage = String(localized: "There’s no text to process")
            return
        }
        enhancementCoordinator.pendingEnhancementTarget = target
        openWindow(id: "rewriteInstruction")
    }

    private func startProofread() {
        startEnhancement(mode: .proofread, instruction: nil)
    }

    private func startRewrite(instruction: String) {
        startEnhancement(mode: .rewrite, instruction: instruction)
    }

    private func startEnhancement(mode: TextEnhancementMode, instruction: String?) {
        enhancementErrorMessage = nil
        guard let target = currentEnhancementTarget() else {
            enhancementErrorMessage = String(localized: "There’s no text to process")
            return
        }

        let chatProvider = APIProvider.effectiveChatProvider
        guard let resolved = APIKeyResolver.resolve(for: chatProvider) else {
            enhancementErrorMessage = String(localized: "No API key. Add one in Settings.")
            settingsSelectedTabRaw = SettingsTab.account.rawValue
            openSettings()
            return
        }

        let hotwords = hotwordsStore.isEnabled ? hotwordsStore.selectedWords() : []
        let model = APIProvider.effectiveChatModel
        enhancementCoordinator.startEnhancement(
            target: target,
            mode: mode,
            instruction: instruction,
            apiKey: resolved.key,
            model: model,
            provider: chatProvider,
            hotwords: hotwords
        )
        openWindow(id: "enhancementReview")
    }

    private func currentEnhancementTarget() -> TextEnhancementTarget? {
        let fullText = dictation.text
        let trimmed = fullText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if selectedEditorRange.length > 0, let range = Range(selectedEditorRange, in: fullText) {
            let selectedText = String(fullText[range])
            if !selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return TextEnhancementTarget(
                    fullText: fullText,
                    range: NSRange(range, in: fullText),
                    originalText: selectedText,
                    isSelection: true
                )
            }
        }

        let fullRange = NSRange(fullText.startIndex..<fullText.endIndex, in: fullText)
        return TextEnhancementTarget(
            fullText: fullText,
            range: fullRange,
            originalText: fullText,
            isSelection: false
        )
    }

}

// Sub-views moved to SettingsView.swift

struct TextEnhancementTarget {
    let fullText: String
    let range: NSRange
    let originalText: String
    let isSelection: Bool
}

final class TextEnhancementReviewState: ObservableObject, Identifiable {
    let id = UUID()
    let mode: TextEnhancementMode
    let originalFullText: String
    let originalText: String
    let targetRange: NSRange
    let isSelection: Bool
    let instruction: String?

    @Published var revisedText: String {
        didSet {
            scheduleRefreshChanges()
        }
    }

    /// 流式生成时每个 delta 都会改 revisedText；字符级 diff 约 O(N·D)，
    /// 逐 delta 计算会让长文本改写时主线程掉帧，故合并到固定间隔内最多算一次
    private static let diffRefreshInterval: Duration = .milliseconds(120)
    private var pendingDiffRefresh: Task<Void, Never>?
    /// diff 在后台计算；同一时刻只跑一个，期间到达的刷新请求在其结束后用最新文本补算一次
    private var isComputingDiff = false
    private var needsDiffAfterCurrent = false

    @Published var insertedRanges: [NSRange] = []
    @Published var removedRanges: [NSRange] = []
    @Published var isGenerating: Bool = false
    @Published var isRegenerating: Bool = false
    @Published var errorMessage: String?

    init(
        mode: TextEnhancementMode,
        originalFullText: String,
        originalText: String,
        targetRange: NSRange,
        isSelection: Bool,
        instruction: String?,
        revisedText: String
    ) {
        self.mode = mode
        self.originalFullText = originalFullText
        self.originalText = originalText
        self.targetRange = targetRange
        self.isSelection = isSelection
        self.instruction = instruction
        self.revisedText = revisedText
        refreshChanges()
    }

    var changeCount: Int {
        insertedRanges.count + removedRanges.count
    }

    private func scheduleRefreshChanges() {
        guard pendingDiffRefresh == nil else { return }
        pendingDiffRefresh = Task { [weak self] in
            try? await Task.sleep(for: Self.diffRefreshInterval)
            guard !Task.isCancelled, let self else { return }
            self.refreshChanges()
        }
    }

    /// 立即开始计算（流结束时调用，终态不等合并间隔）。
    /// 计算在后台执行，结果回到主线程发布；正在计算时只记一笔，结束后用最新文本补算，
    /// 保证最终高亮对应终态文本，且长文本时不会堆积多个并发计算
    func refreshChanges() {
        pendingDiffRefresh?.cancel()
        pendingDiffRefresh = nil
        guard !isComputingDiff else {
            needsDiffAfterCurrent = true
            return
        }
        isComputingDiff = true
        let original = originalText
        let revised = revisedText
        Task { [weak self] in
            let summary = await TextDiff.changeSummary(original: original, revised: revised)
            guard let self else { return }
            self.isComputingDiff = false
            self.insertedRanges = summary.insertedRanges
            self.removedRanges = summary.removedRanges
            if self.needsDiffAfterCurrent {
                self.needsDiffAfterCurrent = false
                self.refreshChanges()
            }
        }
    }
}

nonisolated private struct TextDiff {
    struct Summary {
        let insertedRanges: [NSRange]
        let removedRanges: [NSRange]
    }

    /// 字符级 diff 约 O(N·D)，长文本改写时可达数十毫秒，放到后台执行
    @concurrent
    static func changeSummary(original: String, revised: String) async -> Summary {
        let originalArray = Array(original)
        let revisedArray = Array(revised)
        let diff = revisedArray.difference(from: originalArray)
        var insertionOffsets: [Int] = []
        var removalOffsets: [Int] = []

        for change in diff {
            switch change {
            case .insert(let offset, _, _):
                insertionOffsets.append(offset)
            case .remove(let offset, _, _):
                removalOffsets.append(offset)
            }
        }

        let insertedRanges = ranges(from: insertionOffsets, in: revised)
        let removedRanges = ranges(from: removalOffsets, in: original)
        return Summary(insertedRanges: insertedRanges, removedRanges: removedRanges)
    }

    private static func rangeFromOffsets(start: Int, length: Int, in text: String) -> NSRange? {
        guard start >= 0, length > 0, start + length <= text.count else { return nil }
        let startIndex = text.index(text.startIndex, offsetBy: start)
        let endIndex = text.index(startIndex, offsetBy: length)
        return NSRange(startIndex..<endIndex, in: text)
    }

    private static func ranges(from offsets: [Int], in text: String) -> [NSRange] {
        guard !offsets.isEmpty else { return [] }
        let sortedOffsets = offsets.sorted()
        var ranges: [NSRange] = []
        var rangeStart = sortedOffsets[0]
        var previousOffset = sortedOffsets[0]

        for offset in sortedOffsets.dropFirst() {
            if offset == previousOffset + 1 {
                previousOffset = offset
                continue
            }
            if let range = rangeFromOffsets(start: rangeStart, length: previousOffset - rangeStart + 1, in: text) {
                ranges.append(range)
            }
            rangeStart = offset
            previousOffset = offset
        }

        if let range = rangeFromOffsets(start: rangeStart, length: previousOffset - rangeStart + 1, in: text) {
            ranges.append(range)
        }
        return ranges
    }
}

struct RewriteInstructionSheet: View {
    @Binding var instructionText: String
    let onCancel: () -> Void
    let onConfirm: () -> Void

    @AppStorage("uiFontPointSize") private var uiFontPointSize: Double = 0
    @AppStorage("editorFontPointSize") private var editorFontPointSize: Double = 0

    private var uiFont: Font {
        let size = uiFontPointSize > 0 ? uiFontPointSize : Double(NSFont.systemFontSize)
        return .system(size: CGFloat(size))
    }

    private var editorFont: Font {
        let size = editorFontPointSize > 0 ? editorFontPointSize : Double(NSFont.systemFontSize)
        return .system(size: CGFloat(size))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rewrite Instructions")
                .fontWeight(.semibold)

            Text("Add any extra requirements (such as “more formal”). You can also leave this empty.")
                .foregroundStyle(.secondary)

            TextEditor(text: $instructionText)
                .font(editorFont)
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
                )
                .frame(minHeight: LayoutConstants.enhancementReviewTextMinHeight)

            HStack(spacing: 8) {
                Button(action: {
                    onCancel()
                }) {
                    Text("Cancel")
                        .font(uiFont)
                }
                .pointingHandCursor()
                .buttonStyle(.bordered)

                Spacer()

                Button(action: {
                    onConfirm()
                }) {
                    Text("Start Rewriting")
                        .font(uiFont)
                }
                .pointingHandCursor()
                .buttonStyle(.bordered)
            }
        }
        .padding()
        .tint(.accentColor)
        .frame(minWidth: LayoutConstants.enhancementReviewSheetWidth)
        .font(uiFont)
    }
}

struct RewriteInstructionWindow: View {
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @EnvironmentObject var hotwordsStore: HotwordsStore
    @EnvironmentObject var enhancementCoordinator: TextEnhancementCoordinator
    @State private var instructionText: String = ""
    @State private var errorMessage: String?

    var body: some View {
        RewriteInstructionSheet(
            instructionText: $instructionText,
            onCancel: {
                instructionText = ""
                enhancementCoordinator.pendingEnhancementTarget = nil
                dismissWindow()
            },
            onConfirm: {
                confirm()
            }
        )
        .overlay(alignment: .topLeading) {
            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .padding()
            }
        }
    }

    private func confirm() {
        errorMessage = nil

        guard let target = enhancementCoordinator.pendingEnhancementTarget else {
            errorMessage = String(localized: "This has expired. Click “Rewrite” again.")
            return
        }
        let chatProvider = APIProvider.effectiveChatProvider
        guard let resolved = APIKeyResolver.resolve(for: chatProvider) else {
            errorMessage = String(localized: "No API key. Add one in Settings.")
            openSettings()
            return
        }

        let hotwords = hotwordsStore.isEnabled ? hotwordsStore.selectedWords() : []
        let trimmed = instructionText.trimmingCharacters(in: .whitespacesAndNewlines)
        let instruction: String? = trimmed.isEmpty ? nil : trimmed
        let model = APIProvider.effectiveChatModel

        enhancementCoordinator.startEnhancement(
            target: target,
            mode: .rewrite,
            instruction: instruction,
            apiKey: resolved.key,
            model: model,
            provider: chatProvider,
            hotwords: hotwords
        )
        openWindow(id: "enhancementReview")

        instructionText = ""
        enhancementCoordinator.pendingEnhancementTarget = nil
        dismissWindow()
    }
}

struct TextEnhancementReviewSheet: View {
    @ObservedObject var state: TextEnhancementReviewState
    let onAdopt: () -> Void
    let onDiscard: () -> Void
    let onRegenerate: () -> Void
    let onStop: () -> Void

    @AppStorage("uiFontPointSize") private var uiFontPointSize: Double = 0
    @AppStorage("editorFontPointSize") private var editorFontPointSize: Double = 0

    private var uiFont: Font {
        let size = uiFontPointSize > 0 ? uiFontPointSize : Double(NSFont.systemFontSize)
        return .system(size: CGFloat(size))
    }

    private var editorNSFont: NSFont {
        let size = editorFontPointSize > 0 ? editorFontPointSize : Double(NSFont.systemFontSize)
        return NSFont.systemFont(ofSize: CGFloat(size))
    }

    private var modeTitle: String {
        switch state.mode {
        case .proofread:
            String(localized: "Proofreading Result")
        case .rewrite:
            String(localized: "Rewriting Result")
        case .polish:
            String(localized: "Polishing Result")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(modeTitle)
                    .fontWeight(.semibold)
                Spacer()
                if state.isGenerating || state.isRegenerating {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text(state.isRegenerating ? "Regenerating…" : "Generating…")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("\(state.changeCount) changes")
                        .foregroundStyle(.secondary)
                }
            }

            AutoScrollingTextEditor(
                text: .constant(state.originalText),
                selectedRange: .constant(NSRange(location: 0, length: 0)),
                font: editorNSFont,
                isEditable: false,
                highlightSegments: state.removedRanges.map { TextHighlightSegment(range: $0, color: .systemRed) },
                highlightEnabled: true,
                showBorder: true
            )
            .frame(minHeight: LayoutConstants.enhancementReviewTextMinHeight)

            AutoScrollingTextEditor(
                text: .constant(state.revisedText),
                selectedRange: .constant(NSRange(location: 0, length: 0)),
                font: editorNSFont,
                isEditable: false,
                highlightSegments: state.insertedRanges.map { TextHighlightSegment(range: $0, color: .systemGreen) },
                highlightEnabled: true,
                showBorder: true
            )
            .frame(minHeight: LayoutConstants.enhancementReviewTextMinHeight)

            Text("This result is AI-generated and can be wrong")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let errorMessage = state.errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
            }

            HStack(spacing: 8) {
                Button(action: {
                    onRegenerate()
                }) {
                    Text("Regenerate")
                        .font(uiFont)
                }
                .pointingHandCursor()
                .buttonStyle(.bordered)
                .disabled(state.isRegenerating || state.isGenerating)

                Button(action: {
                    onStop()
                }) {
                    Text("Stop Generating")
                        .font(uiFont)
                }
                .pointingHandCursor()
                .buttonStyle(.bordered)
                .disabled(!(state.isRegenerating || state.isGenerating))

                Spacer()

                Button(action: {
                    onDiscard()
                }) {
                    Text("Discard")
                        .font(uiFont)
                }
                .pointingHandCursor()
                .buttonStyle(.bordered)

                Button(action: {}) {
                    Text("Placeholder")
                        .font(uiFont)
                }
                .buttonStyle(.bordered)
                .disabled(true)
                .hidden()

                Button(action: {
                    onAdopt()
                }) {
                    Text("Accept")
                        .font(uiFont)
                }
                .pointingHandCursor()
                .buttonStyle(.bordered)
                .disabled(state.isRegenerating || state.isGenerating || state.revisedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding()
        .tint(.accentColor)
        .frame(minWidth: LayoutConstants.enhancementReviewSheetWidth)
        .font(uiFont)
    }
}

struct TextEnhancementReviewWindow: View {
    @EnvironmentObject var enhancementCoordinator: TextEnhancementCoordinator
    @Environment(\.dismissWindow) private var dismissWindow
    @AppStorage("uiFontPointSize") private var uiFontPointSize: Double = 0

    private var uiFont: Font {
        let size = uiFontPointSize > 0 ? uiFontPointSize : Double(NSFont.systemFontSize)
        return .system(size: CGFloat(size))
    }

    var body: some View {
        Group {
            if let state = enhancementCoordinator.state {
                TextEnhancementReviewSheet(
                    state: state,
                    onAdopt: {
                        if enhancementCoordinator.apply(usingOriginal: false) {
                            dismissWindow(id: "enhancementReview")
                        }
                    },
                    onDiscard: {
                        enhancementCoordinator.discard()
                        dismissWindow(id: "enhancementReview")
                    },
                    onRegenerate: { enhancementCoordinator.regenerateEnhancement() },
                    onStop: { enhancementCoordinator.stopGeneration() }
                )
            } else {
                VStack(spacing: 8) {
                    Text("No proofreading or rewriting result to show")
                        .foregroundStyle(.secondary)
                }
                .padding()
                .frame(minWidth: LayoutConstants.enhancementReviewSheetWidth)
            }
        }
        .font(uiFont)
        .environment(\.font, uiFont)
    }
}
