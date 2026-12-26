import SwiftUI
import Carbon
import UniformTypeIdentifiers
import AppKit

// MARK: - Settings View

struct SettingsView: View {
    @EnvironmentObject var hotwordsStore: HotwordsStore
    @AppStorage("settingsSelectedTab") private var settingsSelectedTabRaw: String = SettingsTab.general.rawValue

    private var selectedTab: Binding<SettingsTab> {
        Binding(
            get: { SettingsTab(rawValue: settingsSelectedTabRaw) ?? .general },
            set: { settingsSelectedTabRaw = $0.rawValue }
        )
    }

    var body: some View {
        TabView(selection: selectedTab) {
            ScrollView {
                GeneralSettingsView()
            }
                .tabItem {
                    Label("通用", systemImage: "gear")
                        .fixedSize()
                }
                .tag(SettingsTab.general)

            ScrollView {
                DictationSettingsView()
                    .environmentObject(hotwordsStore)
            }
                .tabItem {
                    Label("听写", systemImage: "mic")
                        .fixedSize()
                }
                .tag(SettingsTab.dictation)

            ScrollView {
                AccountSettingsView()
            }
                .tabItem {
                    Label("账户", systemImage: "person.circle")
                        .fixedSize()
                }
                .tag(SettingsTab.account)

            ScrollView {
                AdvancedSettingsView()
            }
                .tabItem {
                    Label("高级", systemImage: "gearshape.2")
                        .fixedSize()
                }
                .tag(SettingsTab.advanced)
        }
        // 确保 TabView 宽度固定，高度自适应内容
        .frame(width: 350)
    }
}

struct HotwordsManagerWindow: View {
    @EnvironmentObject var hotwordsStore: HotwordsStore
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        HotwordsSettingsView(store: hotwordsStore, onDone: { dismissWindow() })
    }
}

// MARK: - Hotwords Settings View

struct HotwordsSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: HotwordsStore
    var onDone: (() -> Void)? = nil
    @State private var editingText: String = ""
    @State private var isAddingSet: Bool = false
    @State private var isRenamingSet: Bool = false
    @State private var newSetName: String = ""

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text("热词管理")
                    .font(.headline)
                Spacer()
                Button("完成") {
                    if let onDone {
                        onDone()
                    } else {
                        dismiss()
                    }
                }
            }

            HStack(spacing: 8) {
                Picker("当前集合", selection: $store.selectedSetName) {
                    ForEach(store.allSetNames, id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
                .onChange(of: store.selectedSetName) {
                    loadText()
                }

                Button(action: {
                    newSetName = store.selectedSetName
                    isRenamingSet = true
                }) {
                    Image(systemName: "pencil")
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.borderless)
                .help("重命名集合")

                Button(action: { isAddingSet = true }) {
                    Image(systemName: "plus")
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.borderless)
                .help("新建集合")

                Button(action: {
                    guard store.allSetNames.count > 1 else { return }
                    store.deleteSelectedSet()
                    loadText()
                }) {
                    Image(systemName: "minus")
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.borderless)
                .disabled(store.allSetNames.count <= 1)
                .help("删除当前集合")
            }

            TextEditor(text: $editingText)
                .font(.body)
                .frame(minHeight: 200)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
                .onChange(of: editingText) { _, newValue in
                    store.updateSelectedWords(fromMultilineText: newValue)
                }

            Text("每行一个词，总数不超过 100 个。热词有助于提高特定名词的识别准确率。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(minWidth: 400, minHeight: 400)
        .onAppear {
            loadText()
        }
        .sheet(isPresented: $isAddingSet) {
            VStack(spacing: 16) {
                Text("新建热词集合")
                    .font(.headline)
                TextField("集合名称", text: $newSetName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                HStack {
                    Button("取消") {
                        isAddingSet = false
                        newSetName = ""
                    }
                    Button("创建") {
                        store.createSet(named: newSetName)
                        loadText()
                        isAddingSet = false
                        newSetName = ""
                    }
                    .disabled(newSetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding()
        }
        .sheet(isPresented: $isRenamingSet) {
            VStack(spacing: 16) {
                Text("重命名集合")
                    .font(.headline)
                TextField("集合名称", text: $newSetName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                HStack {
                    Button("取消") {
                        isRenamingSet = false
                        newSetName = ""
                    }
                    Button("确定") {
                        store.renameSelectedSet(to: newSetName)
                        isRenamingSet = false
                        newSetName = ""
                    }
                    .disabled(newSetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || newSetName == store.selectedSetName)
                }
            }
            .padding()
        }
    }

    private func loadText() {
        editingText = store.selectedWords().joined(separator: "\n")
    }
}

// MARK: - General Settings View

struct GeneralSettingsView: View {
    @AppStorage("windowAlwaysOnTopEnabled") private var windowAlwaysOnTopEnabled: Bool = false
    @AppStorage("uiFontPointSize") private var uiFontPointSize: Double = 0
    @AppStorage("editorFontPointSize") private var editorFontPointSize: Double = 0

    @AppStorage("appearanceNativePolishEnabled") private var appearanceNativePolishEnabled: Bool = true
    @AppStorage("appearanceStatusAnimationEnabled") private var appearanceStatusAnimationEnabled: Bool = true
    @AppStorage("appearanceMagicBorderEnabled") private var appearanceMagicBorderEnabled: Bool = false

    @State private var uiFontPointSizeText: String = ""
    @State private var editorFontPointSizeText: String = ""

    var body: some View {
        Form {
            Section {
                Toggle("窗口置顶", isOn: $windowAlwaysOnTopEnabled)
            } header: {
                Text("窗口与行为")
            }

            Section {
                ForEach(PrivacyPane.allCases) { pane in
                    PermissionRow(pane: pane)
                }
            } header: {
                Text("系统权限")
            } footer: {
                Text("授权位置：系统设置 → 隐私与安全。重装应用后签名会变化，若「\(PrivacyPane.accessibility.title)」里已打开开关却仍提示未授权，请在该列表中先点「−」移除本应用，再重新授权。")
                    .foregroundStyle(.secondary)
            }

            Section("外观") {
                LabeledContent("界面字号") {
                    TextField("", text: $uiFontPointSizeText)
                        .frame(width: 50)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            if let parsed = parseFontPointSize(from: uiFontPointSizeText) {
                                uiFontPointSize = Double(parsed)
                                uiFontPointSizeText = String(parsed)
                            } else {
                                uiFontPointSizeText = String(Int(uiFontPointSize))
                            }
                        }
                }

                LabeledContent("文本框字号") {
                    TextField("", text: $editorFontPointSizeText)
                        .frame(width: 50)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            if let parsed = parseFontPointSize(from: editorFontPointSizeText) {
                                editorFontPointSize = Double(parsed)
                                editorFontPointSizeText = String(parsed)
                            } else {
                                editorFontPointSizeText = String(Int(editorFontPointSize))
                            }
                        }
                }

                Toggle("状态动效", isOn: $appearanceStatusAnimationEnabled)
                Toggle("魔幻外框", isOn: $appearanceMagicBorderEnabled)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            uiFontPointSizeText = formatFontPointSize(uiFontPointSize)
            editorFontPointSizeText = formatFontPointSize(editorFontPointSize)
        }
    }

    private func formatFontPointSize(_ value: Double) -> String {
        String(Int(value > 0 ? value : NSFont.systemFontSize))
    }
}

// MARK: - Permission Row

private struct PermissionRow: View {
    let pane: PrivacyPane
    @State private var isGranted: Bool = false

    var body: some View {
        LabeledContent {
            if isGranted {
                Label("已授权", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Button("授权…") {
                    pane.requestAuthorization()
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(pane.title)
                Text(pane.purpose)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear { isGranted = pane.isGranted }
        // 用户在系统设置里改完权限切回应用时刷新状态
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isGranted = pane.isGranted
        }
    }
}

// MARK: - Dictation Settings View

struct DictationSettingsView: View {
    @EnvironmentObject var hotwordsStore: HotwordsStore
    @Environment(\.openWindow) private var openWindow

    @AppStorage("dictationStyleMode") private var styleMode: DictationStyleMode = .verbatim
    @AppStorage("polishedPreset") private var preset: PolishedPreset = .general
    @AppStorage("polishedStrategy") private var strategy: PolishedStrategy = .auto
    @AppStorage("micSegmentDurationSeconds") private var micSegmentDurationSeconds: Double = 8
    @AppStorage("micSilenceCutEnabled") private var micSilenceCutEnabled: Bool = true
    @AppStorage("micSilenceThresholdDecibels") private var micSilenceThresholdDecibels: Double = -45
    @AppStorage("micMinSilenceSeconds") private var micMinSilenceSeconds: Double = 0.18
    @AppStorage("useStreamMode") private var useStreamMode: Bool = true
    @AppStorage("insertionMode") private var insertionMode: InsertionMode = .app
    @AppStorage("smartOptionKeyEnabled") private var smartOptionKeyEnabled: Bool = true
    @AppStorage("smartModifierKey") private var smartModifierKeyRaw: String = SmartModifierKey.optionAny.rawValue
    @AppStorage("soundEffectsEnabled") private var soundEffectsEnabled: Bool = true

    private var smartModifierKey: SmartModifierKey {
        SmartModifierKey(rawValue: smartModifierKeyRaw) ?? .optionAny
    }

    var body: some View {
        Form {
            Section {
                Picker("默认模式", selection: $styleMode) {
                    ForEach(DictationStyleMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("默认场景", selection: $preset) {
                    ForEach(PolishedPreset.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("即用处理方式", selection: $strategy) {
                    ForEach(PolishedStrategy.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } header: {
                Text("输出风格")
            } footer: {
                Text("通用整理可直接使用 Google smart 或 Microsoft clean。其他场景和模型使用所选 Chat 整理全文。选择「始终用 Chat 整理」可保留原话供恢复。")
                    .foregroundStyle(.secondary)
            }

            Section("快捷键") {
                Toggle("启用按键控制", isOn: $smartOptionKeyEnabled)
                if smartOptionKeyEnabled {
                    Picker("控制按键", selection: $smartModifierKeyRaw) {
                        ForEach(SmartModifierKey.allCases) { key in
                            Text(key.title).tag(key.rawValue)
                        }
                    }
                    Text("双击 \(smartModifierKey.title) 开始；录音中单击 \(smartModifierKey.title) 结束；长按 \(smartModifierKey.title) 按住说话，松开结束")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("提示音") {
                Toggle("开始/停止提示音", isOn: $soundEffectsEnabled)
                Text("提示音仅在开始录音与停止录音时播放")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("文字插入位置", selection: $insertionMode) {
                    ForEach(InsertionMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    ModeRadioButton(
                        title: "实时流式",
                        description: "边说边出字，适合大多数场景，延迟最低",
                        isSelected: useStreamMode,
                        action: { useStreamMode = true }
                    )

                    ModeRadioButton(
                        title: "整句生成",
                        description: "说完再出字，适合写笔记，干扰较少",
                        isSelected: !useStreamMode,
                        action: { useStreamMode = false }
                    )
                }
                .padding(.vertical, 4)
            } header: {
                Text("识别模式")
            }

            Section {
                LabeledContent("启用热词") {
                    HStack(spacing: 12) {
                        Toggle("", isOn: $hotwordsStore.isEnabled)
                            .labelsHidden()
                        Button("管理...") {
                            openWindow(id: "hotwordsManager")
                        }
                    }
                }

                if hotwordsStore.isEnabled {
                    Picker("当前集合", selection: $hotwordsStore.selectedSetName) {
                        ForEach(hotwordsStore.allSetNames, id: \.self) { name in
                            Text(name).tag(name)
                        }
                    }
                }
            } header: {
                Text("热词")
            } footer: {
                Text("热词有助于提高特定名词的识别准确率")
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("目标段长") {
                    HStack(spacing: 6) {
                        Slider(value: $micSegmentDurationSeconds, in: 3...28, step: 1)
                            .frame(width: 150)
                        Text("\(Int(micSegmentDurationSeconds)) 秒")
                            .foregroundStyle(.secondary)
                            .frame(width: 45, alignment: .trailing)
                    }
                }

                Toggle("静音优先切点", isOn: $micSilenceCutEnabled)

                if micSilenceCutEnabled {
                    LabeledContent("静音阈值") {
                        HStack(spacing: 6) {
                            Slider(value: $micSilenceThresholdDecibels, in: -80...(-10), step: 1)
                                .frame(width: 150)
                            Text("\(Int(micSilenceThresholdDecibels)) dB")
                                .foregroundStyle(.secondary)
                                .frame(width: 45, alignment: .trailing)
                        }
                    }
                    LabeledContent("最短静音") {
                        HStack(spacing: 6) {
                            Slider(value: $micMinSilenceSeconds, in: 0.05...0.6, step: 0.01)
                                .frame(width: 150)
                            Text("\(Int((micMinSilenceSeconds * 1000).rounded())) ms")
                                .foregroundStyle(.secondary)
                                .frame(width: 45, alignment: .trailing)
                        }
                    }
                }
            } header: {
                Text("录音分段")
            } footer: {
                Text("尝试在静音处切分音频，而不是强制按时间切断")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Account Settings View

struct AccountSettingsView: View {
    // MARK: API Key 管理（按服务商独立状态）
    @State private var providerKeys: [APIProvider: String] = [:]
    @State private var providerMessages: [APIProvider: String] = [:]
    @State private var isKeySectionExpanded: Bool = false
    @State private var microsoftEndpoint = ""
    @State private var microsoftEndpointFeedback: String?
    @State private var microsoftEndpointSaveFailed = false

    // MARK: 模型选择
    @AppStorage("selectedASRModel") private var selectedASRModel: String = ""
    @AppStorage("selectedChatModel") private var selectedChatModel: String = ""
    // 自定义模型 ID 必须持久化：仅存设置页 @State 会在关窗后丢失，
    // 且请求侧无法解析 __custom__ 哨兵
    @AppStorage("selectedChatModelCustom") private var chatCustomModelText: String = ""
    // 自定义模型 ID 所属服务商（缺省回退至 StepFun 兜底，避免回落到按量计费的 Z.AI）
    @AppStorage("selectedChatModelCustomProvider") private var chatCustomProviderRaw: String = APIProvider.fallbackProvider.rawValue

    // MARK: 推理设置（按服务商）
    @AppStorage("zaiThinkingEnabled") private var zaiThinkingEnabled: Bool = false
    // 仅 GLM-5.3 系列（思考不可禁用）使用；官方推荐默认 max
    @AppStorage("zaiReasoningEffort") private var zaiReasoningEffort: String = "max"
    @AppStorage("stepFunReasoningEffort") private var stepFunReasoningEffort: String = "low"
    @AppStorage("deepSeekThinkingEnabled") private var deepSeekThinkingEnabled: Bool = false
    @AppStorage("deepSeekReasoningEffort") private var deepSeekReasoningEffort: String = "high"
    @AppStorage("inceptionReasoningEffort") private var inceptionReasoningEffort: String = "medium"
    @AppStorage("inceptionDiffusingEnabled") private var inceptionDiffusingEnabled: Bool = false
    @AppStorage(GoogleTextEnhancementClient.effortPreference) private var googleReasoningEffort = ChatReasoningEffort.low.rawValue
    @AppStorage(OpenAITextEnhancementClient.effortPreference) private var openAIReasoningEffort = ChatReasoningEffort.low.rawValue
    @AppStorage("textEnhancementMaxTokens") private var maxTokensSlider: Double = 2048

    // MARK: Computed — 当前选中的 Chat 模型所属服务商
    private var chatModelProvider: APIProvider {
        APIProvider.effectiveChatProvider
    }

    /// 实际生效的 Chat 模型 ID（__custom__ 哨兵在此集中解析）
    private var effectiveChatModel: String {
        APIProvider.effectiveChatModel
    }

    /// 有 ASR 模型的服务商
    private var asrProviders: [APIProvider] {
        APIProvider.allCases.filter { !$0.asrModels.isEmpty }
    }

    var body: some View {
        Form {
            // MARK: API Key 管理
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isKeySectionExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: isKeySectionExpanded ? "chevron.down" : "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .frame(width: 12)
                            Text("API Key 管理")
                            Spacer()
                            Text("\(APIProvider.allCases.filter { APIKeyResolver.peekStatus(for: $0) != .missing }.count)/\(APIProvider.allCases.count) 已配置")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if isKeySectionExpanded {
                        ForEach(Array(APIProvider.allCases), id: \.self) { provider in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(provider.displayName)
                                        .fontWeight(.semibold)
                                    Spacer()
                                    Text(keyStatusText(for: provider))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                HStack(spacing: 8) {
                                    SecureField("API Key", text: binding(forKey: provider))
                                        .textFieldStyle(.roundedBorder)
                                    Button("保存") {
                                        saveKey(for: provider)
                                    }
                                    .buttonStyle(.bordered)
                                    .disabled((providerKeys[provider] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                    Button("清除", role: .destructive) {
                                        clearKey(for: provider)
                                    }
                                    .buttonStyle(.bordered)
                                }

                                if let msg = providerMessages[provider], !msg.isEmpty {
                                    Text(msg)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                if provider == .microsoft {
                                    microsoftEndpointFields
                                }
                            }
                        }
                    }
                }
            }

            // MARK: 听写模型选择
            Section {
                Picker("听写模型", selection: $selectedASRModel) {
                    ForEach(asrProviders, id: \.self) { provider in
                        Section(provider.displayName) {
                            ForEach(provider.asrModels, id: \.self) { model in
                                Text(model).tag(model)
                            }
                        }
                    }
                }
                .pickerStyle(.menu)
            } header: {
                Text("听写模型")
            }

            // MARK: 文本增强模型选择
            Section {
                Picker("文本增强模型", selection: $selectedChatModel) {
                    ForEach(APIProvider.chatProviders, id: \.self) { provider in
                        Section(provider.displayName) {
                            ForEach(provider.chatModels, id: \.self) { model in
                                Text(model).tag(model)
                            }
                        }
                    }
                    Text("手动输入").tag("__custom__")
                }
                .pickerStyle(.menu)

                if selectedChatModel == "__custom__" {
                    TextField("模型 ID", text: $chatCustomModelText)
                        .textFieldStyle(.roundedBorder)
                    Picker("服务商", selection: $chatCustomProviderRaw) {
                        ForEach(APIProvider.chatProviders, id: \.self) { provider in
                            Text(provider.displayName).tag(provider.rawValue)
                        }
                    }
                    .pickerStyle(.menu)
                }
            } header: {
                Text("文本增强模型")
            } footer: {
                Text("支持手动输入自定义模型 ID 并选择其所属服务商（决定接口与 API Key），未选择时默认 StepFun (阶跃星辰)。")
                    .foregroundStyle(.secondary)
            }

            // MARK: 推理力度（动态）
            Section {
                // Z.AI: 思考模式（GLM-5.3 系列思考不可禁用，改为推理档位）
                if chatModelProvider == .zai {
                    if TextEnhancementModelCatalog.thinkingAlwaysOn(effectiveChatModel) {
                        LabeledContent("推理力度") {
                            Picker("", selection: $zaiReasoningEffort) {
                                Text("低").tag("low")
                                Text("高").tag("high")
                                Text("最高").tag("max")
                            }
                            .pickerStyle(.menu)
                            .frame(width: LayoutConstants.settingsSliderMaxWidth)
                        }
                    } else {
                        Toggle("思考模式", isOn: $zaiThinkingEnabled)
                    }
                }

                // StepFun: 推理力度
                if chatModelProvider == .stepFun {
                    LabeledContent("推理力度") {
                        Picker("", selection: $stepFunReasoningEffort) {
                            Text("低").tag("low")
                            Text("中").tag("medium")
                            Text("高").tag("high")
                        }
                        .pickerStyle(.menu)
                        .frame(width: LayoutConstants.settingsSliderMaxWidth)
                    }
                }

                // DeepSeek: 思考模式 + 推理力度
                if chatModelProvider == .deepSeek {
                    Toggle("思考模式", isOn: $deepSeekThinkingEnabled)
                    LabeledContent("推理力度") {
                        Picker("", selection: $deepSeekReasoningEffort) {
                            Text("低").tag("low")
                            Text("高").tag("high")
                            Text("最高").tag("max")
                        }
                        .pickerStyle(.menu)
                        .frame(width: LayoutConstants.settingsSliderMaxWidth)
                    }
                }

                // Inception: 推理力度
                if chatModelProvider == .inception {
                    LabeledContent("推理力度") {
                        Picker("", selection: $inceptionReasoningEffort) {
                            Text("即时").tag("instant")
                            Text("低").tag("low")
                            Text("中").tag("medium")
                            Text("高").tag("high")
                        }
                        .pickerStyle(.menu)
                        .frame(width: LayoutConstants.settingsSliderMaxWidth)
                    }

                    LabeledContent("扩散效果") {
                        Toggle("", isOn: $inceptionDiffusingEnabled)
                            .toggleStyle(.switch)
                    }
                }

                if chatModelProvider == .google {
                    reasoningPicker($googleReasoningEffort, levels: GoogleTextEnhancementClient.efforts)
                }
                if chatModelProvider == .openAI {
                    reasoningPicker($openAIReasoningEffort, levels: OpenAITextEnhancementClient.efforts)
                }

                // 最大输出 Token（所有 Chat 模型通用）
                LabeledContent("最大输出 Token") {
                    HStack(spacing: 8) {
                        Slider(value: $maxTokensSlider, in: 256...8192, step: 256)
                            .frame(width: 120)
                        TextField("", value: $maxTokensSlider, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 64)
                            // 失焦提交不触发 onSubmit，下限须在值变化时统一兜底
                            .onChange(of: maxTokensSlider) { _, newValue in
                                if newValue < 256 { maxTokensSlider = 256 }
                            }
                    }
                }
            } header: {
                Text("校对/改写设置")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    reasoningFooterText
                    Text("最大输出 Token 默认 2048。")
                }
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            migrateIfNeeded()
            ensureDefaults()
        }
    }

    // MARK: - Reasoning Footer

    private func reasoningPicker(_ preference: Binding<String>, levels: [ChatReasoningEffort]) -> some View {
        let selection = Binding(
            get: { ChatReasoningEffort.resolve(preference.wrappedValue, allowed: levels).rawValue },
            set: { preference.wrappedValue = $0 }
        )
        return LabeledContent("推理力度") {
            Picker("", selection: selection) {
                ForEach(levels, id: \.rawValue) { level in
                    Text(level.rawValue).tag(level.rawValue)
                }
            }
            .pickerStyle(.menu)
            .frame(width: LayoutConstants.settingsSliderMaxWidth)
        }
    }

    @ViewBuilder
    private var reasoningFooterText: some View {
        switch chatModelProvider {
        case .zai:
            if TextEnhancementModelCatalog.thinkingAlwaysOn(effectiveChatModel) {
                Text("该模型始终进行思考，无法关闭。推理力度控制思考深度：「低」响应最快，「最高」为官方推荐档位，适合复杂文本。")
            } else {
                Text("开启思考模式后，模型会先进行推理分析，再输出校对结果。适合复杂文本，但响应更慢且消耗更多 Token。")
            }
        case .stepFun:
            Text("推理力度控制模型的思考深度。「低」适合简单校对，「高」适合复杂文本的深度分析。")
        case .deepSeek:
            Text("开启思考模式后，DeepSeek 会先进行推理再输出结果。推理力度控制思考深度。")
        case .inception:
            VStack(alignment: .leading, spacing: 4) {
                Text("推理力度控制 Mercury 模型的思考深度。「即时」最快，「高」适合复杂文本。")
                if inceptionDiffusingEnabled {
                    Text("扩散效果已开启：生成时会展示 noisy tokens 逐步精炼为正确文本的过程（不计费）。")
                }
            }
        case .google:
            Text("Gemini 4 始终进行思考。推理和正文共用 Token 上限。长文本或较高推理力度可适当调高上限。")
        case .openAI:
            Text("GPT-6 Luna 可用 none 关闭思考。开启时，推理和正文共用 Token 上限。")
        case .microsoft:
            EmptyView()
        }
    }

    // MARK: - Key Binding Helper

    private func binding(forKey provider: APIProvider) -> Binding<String> {
        Binding(
            get: { providerKeys[provider] ?? "" },
            set: { providerKeys[provider] = $0 }
        )
    }

    private func keyStatusText(for provider: APIProvider) -> String {
        credentialStatusText(APIKeyResolver.peekStatus(for: provider))
    }

    private func credentialStatusText(_ status: APIKeyStatus, missing: String = "未配置") -> String {
        switch status {
        case .keychain: return "Keychain"
        case .keychainNeedsUnlock: return "需解锁"
        case .environment: return "环境变量"
        case .missing: return missing
        }
    }

    private var microsoftEndpointFields: some View {
        let account = MicrosoftSpeechConfiguration.endpointAccount
        let status = APIKeyResolver.peekStatus(account: account, environmentVariable: account)
        let endpoint = microsoftEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading) {
            HStack {
                Text("Azure Speech 端点")
                Spacer()
                Text(credentialStatusText(status, missing: "区域端点"))
                    .foregroundStyle(.secondary)
            }
            .font(.caption)

            HStack {
                TextField("Azure Speech 端点", text: $microsoftEndpoint, prompt: Text("https://"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                Button("保存") {
                    updateMicrosoftEndpoint {
                        _ = try MicrosoftSpeechConfiguration.transcriptionURL(for: endpoint)
                        try KeychainAPIKeyStore.save(endpoint, account: account)
                    }
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("保存 Azure Speech 端点")
                .disabled(endpoint.isEmpty)
                Button("清除", role: .destructive) {
                    updateMicrosoftEndpoint {
                        try KeychainAPIKeyStore.delete(account: account)
                    }
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("清除 Azure Speech 端点")
            }
            if let feedback = microsoftEndpointFeedback {
                Label(feedback, systemImage: microsoftEndpointSaveFailed ? "exclamationmark.circle" : "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func updateMicrosoftEndpoint(_ action: () throws -> Void) {
        do {
            try action()
            microsoftEndpoint = ""
            microsoftEndpointSaveFailed = false
            microsoftEndpointFeedback = "端点已更新"
        } catch {
            microsoftEndpointSaveFailed = true
            microsoftEndpointFeedback = error.localizedDescription
        }
    }

    // MARK: - Key Actions

    private func saveKey(for provider: APIProvider) {
        let trimmed = (providerKeys[provider] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try KeychainAPIKeyStore.save(trimmed, account: provider.keychainAccount)
            providerMessages[provider] = "已保存"
            providerKeys[provider] = ""
        } catch {
            providerMessages[provider] = error.localizedDescription
        }
    }

    private func clearKey(for provider: APIProvider) {
        do {
            try KeychainAPIKeyStore.delete(account: provider.keychainAccount)
            providerMessages[provider] = "已清除"
        } catch {
            providerMessages[provider] = error.localizedDescription
        }
    }

    // MARK: - Migration & Defaults

    private func migrateIfNeeded() {
        let defaults = UserDefaults.standard
        let hasMigrated = defaults.bool(forKey: "didMigrateToModelCentric_v1_3_0")

        guard !hasMigrated else { return }

        // 读取旧值
        let oldProviderRaw = defaults.string(forKey: "selectedAPIProvider") ?? APIProvider.fallbackProvider.rawValue
        let oldProvider = APIProvider(rawValue: oldProviderRaw) ?? APIProvider.fallbackProvider
        let oldStepFunASR = defaults.string(forKey: "stepFunASRModel")
        let oldZAIChat = defaults.string(forKey: "textEnhancementModel")
        let oldStepFunChat = defaults.string(forKey: "stepFunChatModel")

        // 迁移 ASR 模型
        if defaults.string(forKey: "selectedASRModel") == nil {
            switch oldProvider {
            case .zai:
                defaults.set("glm-asr-2512", forKey: "selectedASRModel")
            case .stepFun:
                let model = oldStepFunASR ?? StepFunASRModelCatalog.defaultModel
                defaults.set(model, forKey: "selectedASRModel")
            case .deepSeek, .inception:
                defaults.set(APIProvider.fallbackProvider.defaultASRModel, forKey: "selectedASRModel")
            case .microsoft, .google, .openAI:
                defaults.set(oldProvider.defaultASRModel, forKey: "selectedASRModel")
            }
        }

        // 迁移 Chat 模型
        if defaults.string(forKey: "selectedChatModel") == nil {
            switch oldProvider {
            case .zai:
                let model = oldZAIChat ?? TextEnhancementModelCatalog.defaultModel
                defaults.set(model, forKey: "selectedChatModel")
            case .microsoft:
                defaults.set(APIProvider.fallbackProvider.defaultChatModel, forKey: "selectedChatModel")
            case .stepFun:
                let model = oldStepFunChat ?? StepFunChatModelCatalog.defaultModel
                defaults.set(model, forKey: "selectedChatModel")
            case .deepSeek:
                defaults.set(DeepSeekChatModelCatalog.defaultModel, forKey: "selectedChatModel")
            case .inception:
                defaults.set(InceptionChatModelCatalog.defaultModel, forKey: "selectedChatModel")
            case .google, .openAI:
                defaults.set(oldProvider.defaultChatModel, forKey: "selectedChatModel")
            }
        }

        // 迁移旧值："off" 已无意义
        if defaults.string(forKey: "stepFunReasoningEffort") == "off" {
            defaults.set("low", forKey: "stepFunReasoningEffort")
        }

        defaults.set(true, forKey: "didMigrateToModelCentric_v1_3_0")
    }

    /// 确保 @AppStorage 有初始值（迁移后 UserDefaults 可能已有值，这里同步到 @AppStorage）
    private func ensureDefaults() {
        if selectedASRModel.isEmpty {
            selectedASRModel = APIProvider.selectedASRModel
        }
        if selectedChatModel.isEmpty {
            selectedChatModel = APIProvider.selectedChatModel
        }
    }
}

// MARK: - Advanced Settings View

struct AdvancedSettingsView: View {
    @AppStorage("debugNetworkFailureSimulationEnabled") private var debugNetworkFailureSimulationEnabled: Bool = false
    @AppStorage("debugNetworkFailureSimulationProbability") private var debugNetworkFailureSimulationProbability: Double = 0.0
    @AppStorage("typingTimeMultiplier") private var typingTimeMultiplier: Double = 3
    @EnvironmentObject var diagnosticsStore: DiagnosticsStore
    @State private var exportMessage: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("打字耗时倍率") {
                    HStack(spacing: 8) {
                        Slider(value: $typingTimeMultiplier, in: 1...6, step: 0.5)
                            .frame(width: 150)
                        Text(String(format: "%.1fx", typingTimeMultiplier))
                            .foregroundStyle(.secondary)
                            .frame(width: 52, alignment: .trailing)
                    }
                }
            } header: {
                Text("统计")
            } footer: {
                Text("用于计算节省时间：听写时长 x (打字耗时倍率 - 1)")
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("启用模拟失败", isOn: $debugNetworkFailureSimulationEnabled)
                if debugNetworkFailureSimulationEnabled {
                    LabeledContent("失败概率") {
                        HStack(spacing: 8) {
                            Slider(value: $debugNetworkFailureSimulationProbability, in: 0.0...1.0)
                                .frame(width: 150)
                            Text("\(Int((debugNetworkFailureSimulationProbability * 100).rounded()))%")
                                .foregroundStyle(.secondary)
                                .frame(width: 40, alignment: .trailing)
                        }
                    }
                }
            } header: {
                Text("网络模拟")
            } footer: {
                Text("仅用于调试目的")
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("诊断信息") {
                    Button("导出...") {
                        exportDiagnostics()
                    }
                    .disabled(diagnosticsStore.entries.isEmpty)
                }

                if let exportMessage {
                    Text(exportMessage)
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }
            } header: {
                Text("诊断")
            } footer: {
                Text("用于排查网络波动/重试等问题，不包含转写文本与 API Key")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func exportDiagnostics() {
        let snapshot = diagnosticsStore.entries
        guard !snapshot.isEmpty else {
            exportMessage = "暂无诊断信息"
            return
        }

        let date = Date()
        let nameFormatter = DateFormatter()
        nameFormatter.locale = Locale(identifier: "en_US_POSIX")
        nameFormatter.timeZone = TimeZone.current
        nameFormatter.dateFormat = "yyyyMMdd_HHmmss"
        let defaultName = "R-ASR-Dictation-diagnostics-\(nameFormatter.string(from: date)).json"

        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [UTType.json]
        panel.nameFieldStringValue = defaultName
        // runModal 保证面板前置并成为按键窗口；begin 在部分窗口层级下
        // 面板会落在其他窗口/Space 后面，用户看不到任何反馈
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            struct Payload: Codable {
                let generatedAt: String
                let entries: [DictationDiagnosticEntry]
            }

            let payload = Payload(generatedAt: isoString(date), entries: snapshot)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(payload)
            try data.write(to: url, options: [.atomic])
            exportMessage = "已导出诊断信息"
        } catch {
            exportMessage = "导出失败：\(error.localizedDescription)"
        }
    }
}



// MARK: - Mode Radio Button

private struct ModeRadioButton: View {
    let title: String
    let description: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18))
                    .foregroundStyle(isSelected ? Color.accentColor : Color(nsColor: .tertiaryLabelColor))

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(.primary)
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
