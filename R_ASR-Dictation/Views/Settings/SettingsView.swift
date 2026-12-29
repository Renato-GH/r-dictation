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
                    Label("General", systemImage: "gear")
                        .fixedSize()
                }
                .tag(SettingsTab.general)

            ScrollView {
                DictationSettingsView()
                    .environmentObject(hotwordsStore)
            }
                .tabItem {
                    Label("Dictation", systemImage: "mic")
                        .fixedSize()
                }
                .tag(SettingsTab.dictation)

            ScrollView {
                AccountSettingsView()
            }
                .tabItem {
                    Label("Account", systemImage: "person.circle")
                        .fixedSize()
                }
                .tag(SettingsTab.account)

            ScrollView {
                AdvancedSettingsView()
            }
                .tabItem {
                    Label("Advanced", systemImage: "gearshape.2")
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
                Text("Manage Hotwords")
                    .font(.headline)
                Spacer()
                Button("Done") {
                    if let onDone {
                        onDone()
                    } else {
                        dismiss()
                    }
                }
            }

            HStack(spacing: 8) {
                Picker("Current Set", selection: $store.selectedSetName) {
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
                .help("Rename Set")

                Button(action: { isAddingSet = true }) {
                    Image(systemName: "plus")
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.borderless)
                .help("New Set")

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
                .help("Delete Current Set")
            }

            TextEditor(text: $editingText)
                .font(.body)
                .frame(minHeight: 200)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
                .onChange(of: editingText) { _, newValue in
                    store.updateSelectedWords(fromMultilineText: newValue)
                }

            Text("One word or phrase per line, up to 100. Hotwords help with names and special terms.")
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
                Text("New Hotword Set")
                    .font(.headline)
                TextField("Set Name", text: $newSetName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                HStack {
                    Button("Cancel") {
                        isAddingSet = false
                        newSetName = ""
                    }
                    Button("Create") {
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
                Text("Rename Set")
                    .font(.headline)
                TextField("Set Name", text: $newSetName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                HStack {
                    Button("Cancel") {
                        isRenamingSet = false
                        newSetName = ""
                    }
                    Button("OK") {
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
                Toggle("Keep Window on Top", isOn: $windowAlwaysOnTopEnabled)
            } header: {
                Text("Window")
            }

            Section {
                ForEach(PrivacyPane.allCases) { pane in
                    PermissionRow(pane: pane)
                }
            } header: {
                Text("System Permissions")
            } footer: {
                Text("These are in System Settings → Privacy & Security. Reinstalling the app changes its signature. If it’s already on under “\(PrivacyPane.accessibility.title)” but still shows as not allowed, remove the app from that list with “−”, then allow it again.")
                    .foregroundStyle(.secondary)
            }

            Section("Appearance") {
                LabeledContent("Interface Text Size") {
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

                LabeledContent("Editor Text Size") {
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

                Toggle("Status Animation", isOn: $appearanceStatusAnimationEnabled)
                Toggle("Magic Border", isOn: $appearanceMagicBorderEnabled)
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
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Button("Allow…") {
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
                Picker("Default Style", selection: $styleMode) {
                    ForEach(DictationStyleMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Default Preset", selection: $preset) {
                    ForEach(PolishedPreset.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Polishing Method", selection: $strategy) {
                    ForEach(PolishedStrategy.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } header: {
                Text("Output Style")
            } footer: {
                Text("General Clean-up can use Google’s smart or Microsoft’s clean mode directly. Other presets and speech models use your text model to polish the full text. Choose “Text Model Only” to keep a verbatim version you can restore.")
                    .foregroundStyle(.secondary)
            }

            Section("Shortcut") {
                Toggle("Use a Key to Control Dictation", isOn: $smartOptionKeyEnabled)
                if smartOptionKeyEnabled {
                    Picker("Key", selection: $smartModifierKeyRaw) {
                        ForEach(SmartModifierKey.allCases) { key in
                            Text(key.title).tag(key.rawValue)
                        }
                    }
                    Text("Double-tap \(smartModifierKey.title) to start, and tap \(smartModifierKey.title) once to stop. Or hold \(smartModifierKey.title) while you talk and release it to stop.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Sounds") {
                Toggle("Start and Stop Sounds", isOn: $soundEffectsEnabled)
                Text("Sounds play only when recording starts and stops")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("Insert Text", selection: $insertionMode) {
                    ForEach(InsertionMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    ModeRadioButton(
                        title: "Live Streaming",
                        description: "Text appears as you speak. Lowest delay, good for most uses",
                        isSelected: useStreamMode,
                        action: { useStreamMode = true }
                    )

                    ModeRadioButton(
                        title: "Whole Segment",
                        description: "Text appears after you finish. Less distracting, good for notes",
                        isSelected: !useStreamMode,
                        action: { useStreamMode = false }
                    )
                }
                .padding(.vertical, 4)
            } header: {
                Text("Recognition Mode")
            }

            Section {
                LabeledContent("Use Hotwords") {
                    HStack(spacing: 12) {
                        Toggle("", isOn: $hotwordsStore.isEnabled)
                            .labelsHidden()
                        Button("Manage…") {
                            openWindow(id: "hotwordsManager")
                        }
                    }
                }

                if hotwordsStore.isEnabled {
                    Picker("Current Set", selection: $hotwordsStore.selectedSetName) {
                        ForEach(hotwordsStore.allSetNames, id: \.self) { name in
                            Text(name).tag(name)
                        }
                    }
                }
            } header: {
                Text("Hotwords")
            } footer: {
                Text("Hotwords help with names and special terms")
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Target Length") {
                    HStack(spacing: 6) {
                        Slider(value: $micSegmentDurationSeconds, in: 3...28, step: 1)
                            .frame(width: 150)
                        Text("\(Int(micSegmentDurationSeconds)) s")
                            .foregroundStyle(.secondary)
                            .frame(width: 45, alignment: .trailing)
                    }
                }

                Toggle("Cut at Pauses", isOn: $micSilenceCutEnabled)

                if micSilenceCutEnabled {
                    LabeledContent("Silence Level") {
                        HStack(spacing: 6) {
                            Slider(value: $micSilenceThresholdDecibels, in: -80...(-10), step: 1)
                                .frame(width: 150)
                            Text("\(Int(micSilenceThresholdDecibels)) dB")
                                .foregroundStyle(.secondary)
                                .frame(width: 45, alignment: .trailing)
                        }
                    }
                    LabeledContent("Shortest Pause") {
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
                Text("Recording Segments")
            } footer: {
                Text("Tries to cut the audio at a pause instead of at a fixed time")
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
                            Text("API Keys")
                            Spacer()
                            Text("\(APIProvider.allCases.filter { APIKeyResolver.peekStatus(for: $0) != .missing }.count)/\(APIProvider.allCases.count) set up")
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
                                    Button("Save") {
                                        saveKey(for: provider)
                                    }
                                    .buttonStyle(.bordered)
                                    .disabled((providerKeys[provider] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                    Button("Clear", role: .destructive) {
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
                Picker("Speech Model", selection: $selectedASRModel) {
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
                Text("Speech Model")
            }

            // MARK: 文本增强模型选择
            Section {
                Picker("Text Model", selection: $selectedChatModel) {
                    ForEach(APIProvider.chatProviders, id: \.self) { provider in
                        Section(provider.displayName) {
                            ForEach(provider.chatModels, id: \.self) { model in
                                Text(model).tag(model)
                            }
                        }
                    }
                    Text("Enter Manually").tag("__custom__")
                }
                .pickerStyle(.menu)

                if selectedChatModel == "__custom__" {
                    TextField("Model ID", text: $chatCustomModelText)
                        .textFieldStyle(.roundedBorder)
                    Picker("Provider", selection: $chatCustomProviderRaw) {
                        ForEach(APIProvider.chatProviders, id: \.self) { provider in
                            Text(provider.displayName).tag(provider.rawValue)
                        }
                    }
                    .pickerStyle(.menu)
                }
            } header: {
                Text("Text Model")
            } footer: {
                Text("You can enter another model ID and choose its provider, which sets the endpoint and API key. The default is StepFun.")
                    .foregroundStyle(.secondary)
            }

            // MARK: 推理力度（动态）
            Section {
                // Z.AI: 思考模式（GLM-5.3 系列思考不可禁用，改为推理档位）
                if chatModelProvider == .zai {
                    if TextEnhancementModelCatalog.thinkingAlwaysOn(effectiveChatModel) {
                        LabeledContent("Reasoning Effort") {
                            Picker("", selection: $zaiReasoningEffort) {
                                Text("Low").tag("low")
                                Text("High").tag("high")
                                Text("Max").tag("max")
                            }
                            .pickerStyle(.menu)
                            .frame(width: LayoutConstants.settingsSliderMaxWidth)
                        }
                    } else {
                        Toggle("Thinking", isOn: $zaiThinkingEnabled)
                    }
                }

                // StepFun: 推理力度
                if chatModelProvider == .stepFun {
                    LabeledContent("Reasoning Effort") {
                        Picker("", selection: $stepFunReasoningEffort) {
                            Text("Low").tag("low")
                            Text("Medium").tag("medium")
                            Text("High").tag("high")
                        }
                        .pickerStyle(.menu)
                        .frame(width: LayoutConstants.settingsSliderMaxWidth)
                    }
                }

                // DeepSeek: 思考模式 + 推理力度
                if chatModelProvider == .deepSeek {
                    Toggle("Thinking", isOn: $deepSeekThinkingEnabled)
                    LabeledContent("Reasoning Effort") {
                        Picker("", selection: $deepSeekReasoningEffort) {
                            Text("Low").tag("low")
                            Text("High").tag("high")
                            Text("Max").tag("max")
                        }
                        .pickerStyle(.menu)
                        .frame(width: LayoutConstants.settingsSliderMaxWidth)
                    }
                }

                // Inception: 推理力度
                if chatModelProvider == .inception {
                    LabeledContent("Reasoning Effort") {
                        Picker("", selection: $inceptionReasoningEffort) {
                            Text("Instant").tag("instant")
                            Text("Low").tag("low")
                            Text("Medium").tag("medium")
                            Text("High").tag("high")
                        }
                        .pickerStyle(.menu)
                        .frame(width: LayoutConstants.settingsSliderMaxWidth)
                    }

                    LabeledContent("Diffusion Effect") {
                        Toggle("", isOn: $inceptionDiffusingEnabled)
                            .toggleStyle(.switch)
                    }
                }

                if chatModelProvider == .google {
                    reasoningPicker($googleReasoningEffort, levels: GoogleTextEnhancementClient.efforts(for: effectiveChatModel))
                }
                if chatModelProvider == .openAI {
                    reasoningPicker($openAIReasoningEffort, levels: OpenAITextEnhancementClient.efforts)
                }

                // 最大输出 Token（所有 Chat 模型通用）
                LabeledContent("Max Output Tokens") {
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
                Text("Proofreading and Rewriting")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    reasoningFooterText
                    Text("Max Output Tokens is 2048 by default.")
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
        return LabeledContent("Reasoning Effort") {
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
                Text("This model always thinks, and that can’t be turned off. Reasoning effort sets how deeply: “Low” responds fastest, and “Max” is the provider’s recommended level for complex text.")
            } else {
                Text("With Thinking on, the model reasons before it returns a result. This suits complex text, but it’s slower and uses more tokens.")
            }
        case .stepFun:
            Text("Reasoning effort sets how deeply the model thinks. “Low” suits simple proofreading, and “High” suits complex text.")
        case .deepSeek:
            Text("With Thinking on, DeepSeek reasons before it returns a result. Reasoning effort sets how deeply it thinks.")
        case .inception:
            VStack(alignment: .leading, spacing: 4) {
                Text("Reasoning effort sets how deeply Mercury thinks. “Instant” is fastest, and “High” suits complex text.")
                if inceptionDiffusingEnabled {
                    Text("Diffusion Effect is on: you’ll see noisy tokens being refined into the final text (these aren’t billed).")
                }
            }
        case .google:
            if GoogleTextEnhancementClient.efforts(for: effectiveChatModel).contains(.minimal) {
                Text("Gemini Helium always thinks; “minimal” barely thinks and responds fastest. Reasoning and output share the token limit, so raise it for long text or higher reasoning effort.")
            } else {
                Text("Gemini 4 always thinks. Reasoning and output share the token limit, so raise it for long text or higher reasoning effort.")
            }
        case .openAI:
            Text("For GPT-6 Luna, “none” turns thinking off. When it’s on, reasoning and output share the token limit.")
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

    private func credentialStatusText(_ status: APIKeyStatus, missing: String = String(localized: "Not set up")) -> String {
        switch status {
        case .keychain: return "Keychain"
        case .keychainNeedsUnlock: return String(localized: "Locked")
        case .environment: return String(localized: "Environment variable")
        case .missing: return missing
        }
    }

    private var microsoftEndpointFields: some View {
        let account = MicrosoftSpeechConfiguration.endpointAccount
        let status = APIKeyResolver.peekStatus(account: account, environmentVariable: account)
        let endpoint = microsoftEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading) {
            HStack {
                Text("Azure Speech Endpoint")
                Spacer()
                Text(credentialStatusText(status, missing: String(localized: "Regional endpoint")))
                    .foregroundStyle(.secondary)
            }
            .font(.caption)

            HStack {
                TextField("Azure Speech Endpoint", text: $microsoftEndpoint, prompt: Text("https://"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                Button("Save") {
                    updateMicrosoftEndpoint {
                        _ = try MicrosoftSpeechConfiguration.transcriptionURL(for: endpoint)
                        try KeychainAPIKeyStore.save(endpoint, account: account)
                    }
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Save Azure Speech Endpoint")
                .disabled(endpoint.isEmpty)
                Button("Clear", role: .destructive) {
                    updateMicrosoftEndpoint {
                        try KeychainAPIKeyStore.delete(account: account)
                    }
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Clear Azure Speech Endpoint")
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
            microsoftEndpointFeedback = String(localized: "Endpoint updated")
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
            providerMessages[provider] = String(localized: "Saved")
            providerKeys[provider] = ""
        } catch {
            providerMessages[provider] = error.localizedDescription
        }
    }

    private func clearKey(for provider: APIProvider) {
        do {
            try KeychainAPIKeyStore.delete(account: provider.keychainAccount)
            providerMessages[provider] = String(localized: "Cleared")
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
                LabeledContent("Typing Time Multiplier") {
                    HStack(spacing: 8) {
                        Slider(value: $typingTimeMultiplier, in: 1...6, step: 0.5)
                            .frame(width: 150)
                        Text(String(format: "%.1fx", typingTimeMultiplier))
                            .foregroundStyle(.secondary)
                            .frame(width: 52, alignment: .trailing)
                    }
                }
            } header: {
                Text("Statistics")
            } footer: {
                Text("Used to work out time saved: dictation time × (typing time multiplier − 1)")
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Simulate Failures", isOn: $debugNetworkFailureSimulationEnabled)
                if debugNetworkFailureSimulationEnabled {
                    LabeledContent("Failure Rate") {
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
                Text("Network Simulation")
            } footer: {
                Text("For debugging only")
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Diagnostic Data") {
                    Button("Export…") {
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
                Text("Diagnostics")
            } footer: {
                Text("Helps track down network problems and retries. It contains no transcripts or API keys")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func exportDiagnostics() {
        let snapshot = diagnosticsStore.entries
        guard !snapshot.isEmpty else {
            exportMessage = String(localized: "No diagnostic data yet")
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
            exportMessage = String(localized: "Diagnostic data exported")
        } catch {
            exportMessage = String(localized: "Couldn’t export: \(error.localizedDescription)")
        }
    }
}



// MARK: - Mode Radio Button

private struct ModeRadioButton: View {
    let title: LocalizedStringKey
    let description: LocalizedStringKey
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
