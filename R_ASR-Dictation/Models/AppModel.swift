import Combine
import Foundation

@MainActor
final class AppModel: ObservableObject {
    let hotwordsStore: HotwordsStore
    let diagnosticsStore: DiagnosticsStore
    let historyStore: TranscriptionHistoryStore
    let optionKeyMonitor: OptionKeyMonitor
    let dictationController: DictationController
    let enhancementCoordinator: TextEnhancementCoordinator

    init() {
        UserDefaults.standard.register(defaults: [
            "soundEffectsEnabled": true,
            "typingTimeMultiplier": 3,
            "textEnhancementMaxTokens": 2048,
            "zaiThinkingEnabled": false,
            // GLM-5.3 系列思考不可禁用，官方推荐推理档位为 max
            "zaiReasoningEffort": "max",
            // "off" 是已确认无效的旧值，全新安装未进设置页前也必须拿到合法默认
            "stepFunReasoningEffort": "low",
            GoogleTextEnhancementClient.effortPreference: ChatReasoningEffort.low.rawValue,
            OpenAITextEnhancementClient.effortPreference: ChatReasoningEffort.low.rawValue
        ])
        for key in ["selectedASRModel", "selectedChatModel"] {
            if let model = UserDefaults.standard.string(forKey: key),
               let replacement = APIProvider.retiredModelReplacements[model] {
                UserDefaults.standard.set(replacement, forKey: key)
            }
        }
        hotwordsStore = HotwordsStore()
        diagnosticsStore = DiagnosticsStore()
        historyStore = TranscriptionHistoryStore()
        optionKeyMonitor = OptionKeyMonitor()
        dictationController = DictationController(
            hotwordsStore: hotwordsStore,
            diagnosticsStore: diagnosticsStore,
            historyStore: historyStore,
            optionKeyMonitor: optionKeyMonitor
        )
        enhancementCoordinator = TextEnhancementCoordinator(dictationController: dictationController)
    }
}

@MainActor
final class TextEnhancementCoordinator: ObservableObject {
    @Published var state: TextEnhancementReviewState?
    @Published var pendingCursorLocation: Int?
    @Published var runningMode: TextEnhancementMode?
    @Published var pendingEnhancementTarget: TextEnhancementTarget?

    private let dictationController: DictationController
    private var apiKey: String?
    private var model: String?
    private var provider: APIProvider = APIProvider.fallbackProvider
    private var hotwords: [String] = []
    private var enhancementTask: Task<Void, Never>?
    private var regenerateTask: Task<Void, Never>?

    init(dictationController: DictationController) {
        self.dictationController = dictationController
    }

    func startEnhancement(
        target: TextEnhancementTarget,
        mode: TextEnhancementMode,
        instruction: String?,
        apiKey: String,
        model: String,
        provider: APIProvider,
        hotwords: [String]
    ) {
        enhancementTask?.cancel()
        regenerateTask?.cancel()
        self.apiKey = apiKey
        self.model = model
        self.provider = provider
        self.hotwords = hotwords

        let reviewState = TextEnhancementReviewState(
            mode: mode,
            originalFullText: target.fullText,
            originalText: target.originalText,
            targetRange: target.range,
            isSelection: target.isSelection,
            instruction: instruction,
            revisedText: ""
        )
        reviewState.isGenerating = true
        state = reviewState
        runningMode = mode

        let expectedID = reviewState.id
        let options = EnhancementStreamOptions(
            enableDiffusing: provider == .inception && UserDefaults.standard.bool(forKey: "inceptionDiffusingEnabled")
        )

        enhancementTask = Task {
            do {
                let client = ProviderFactory.makeTextEnhancementProvider(for: provider, apiKey: apiKey, model: model)
                let stream = client.streamEnhance(
                    text: target.originalText,
                    mode: mode,
                    instruction: instruction,
                    hotwords: hotwords,
                    options: options
                )
                for try await event in stream {
                    guard !Task.isCancelled else { break }
                    switch event {
                    case .delta(let text):
                        reviewState.revisedText += text
                    case .snapshot(let text):
                        reviewState.revisedText = text
                    case .done(let finalText):
                        reviewState.revisedText = finalText
                        reviewState.refreshChanges()
                    }
                }
                reviewState.isGenerating = false
                // 被新任务取消后提前 break 时，句柄已属于新任务，不能清
                guard state?.id == expectedID else { return }
                runningMode = nil
                enhancementTask = nil
            } catch {
                guard let current = state, current.id == expectedID else { return }
                current.isGenerating = false
                runningMode = nil
                enhancementTask = nil
                if error is CancellationError { return }
                current.errorMessage = error.localizedDescription
            }
        }
    }

    func regenerateEnhancement() {
        guard let state else { return }
        guard let apiKey else {
            state.errorMessage = String(localized: "No API key. Add one in Settings.")
            return
        }
        guard let model else {
            state.errorMessage = String(localized: "No model selected")
            return
        }

        regenerateTask?.cancel()
        state.isRegenerating = true
        state.errorMessage = nil
        // 重置文本，准备接收新的流式内容
        state.revisedText = ""
        let originalText = state.originalText
        let mode = state.mode
        let instruction = state.instruction
        let expectedID = state.id
        let hotwords = self.hotwords
        let currentProvider = self.provider
        let options = EnhancementStreamOptions(
            enableDiffusing: currentProvider == .inception && UserDefaults.standard.bool(forKey: "inceptionDiffusingEnabled")
        )

        regenerateTask = Task {
            do {
                let client = ProviderFactory.makeTextEnhancementProvider(for: currentProvider, apiKey: apiKey, model: model)
                let stream = client.streamEnhance(
                    text: originalText,
                    mode: mode,
                    instruction: instruction,
                    hotwords: hotwords,
                    options: options
                )
                for try await event in stream {
                    guard !Task.isCancelled else { break }
                    guard let current = self.state, current.id == expectedID else { return }
                    switch event {
                    case .delta(let text):
                        current.revisedText += text
                    case .snapshot(let text):
                        current.revisedText = text
                    case .done(let finalText):
                        current.revisedText = finalText
                        current.refreshChanges()
                    }
                }
                guard let current = self.state, current.id == expectedID else { return }
                current.isRegenerating = false
                regenerateTask = nil
            } catch {
                guard let current = self.state, current.id == expectedID else { return }
                current.isRegenerating = false
                regenerateTask = nil
                if error is CancellationError { return }
                current.errorMessage = error.localizedDescription
            }
        }
    }

    func stopGeneration() {
        enhancementTask?.cancel()
        regenerateTask?.cancel()
        enhancementTask = nil
        regenerateTask = nil
        runningMode = nil
        state?.isGenerating = false
        state?.isRegenerating = false
        state?.errorMessage = String(localized: "Stopped generating")
    }

    func discard() {
        stopGeneration()
        state = nil
    }

    /// 返回是否已替换；定位失败时保留审阅窗口并显示错误
    @discardableResult
    func apply(usingOriginal: Bool) -> Bool {
        guard let state else { return false }
        let replacement = usingOriginal ? state.originalText : state.revisedText
        // 生成期间编辑器可能已有新听写或手动编辑：按当前文本定位目标再替换，
        // 不能用快照全文重建（会丢掉快照之后的全部改动）
        let current = dictationController.text as NSString
        let targetRange: NSRange
        if NSMaxRange(state.targetRange) <= current.length,
           current.substring(with: state.targetRange) == state.originalText {
            targetRange = state.targetRange
        } else {
            let found = current.range(of: state.originalText)
            guard found.location != NSNotFound else {
                state.errorMessage = String(localized: "The original text has changed, so the part to replace can’t be found. Copy the result and replace it yourself.")
                return false
            }
            targetRange = found
        }
        dictationController.text = current.replacingCharacters(in: targetRange, with: replacement)
        pendingCursorLocation = targetRange.location + (replacement as NSString).length
        self.state = nil
        return true
    }
}
