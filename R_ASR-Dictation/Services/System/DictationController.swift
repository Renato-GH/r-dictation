import AppKit
import AVFoundation
import Combine
import Foundation
import os.log

@MainActor
final class DictationController: ObservableObject {
    private static let logger = Logger(subsystem: "io.github.renato-gh.R-ASR-Dictation", category: "DictationController")
    /// 输入法里未上屏的文字超过这么久没有变化，就不再等它
    private static let compositionWaitLimit: Duration = .seconds(5)
    /// 须短于连续打字时「上屏」到「下一次按键」的间隔，否则一直等不到空档
    private static let compositionPollInterval: Duration = .milliseconds(30)

    @Published var status: DictationStatus = .idle
    @Published var text: String = ""
    @Published var isFileTranscriptionActive = false
    @Published private(set) var lastPolishedSession: LastPolishedSession?
    /// 已生成但没能替换进编辑器的整理稿，供「复制整理稿」使用；下一次听写或文件转写开始时清空
    @Published var unappliedPolish: String?
    @Published var errorMessage: String?
    /// 错误由缺少系统权限引起时，对应的权限项；UI 据此提供「前往授权」入口
    @Published var permissionIssue: PrivacyPane?

    @Published var micInfoText: String?
    @Published var micQueueDepth: Int = 0
    @Published var micSegmentIndex: Int = 0
    @Published var micAttempt: Int = 0
    @Published private(set) var isMicrophoneActive: Bool = false

    /// 主窗口（ContentView）是否在显示：应用内模式的听写文字只有它的编辑器能接收
    var isMainWindowOpen = false
    /// 打开主窗口的请求计数。控制器拿不到 SwiftUI 的 openWindow，
    /// 由常驻的菜单栏图标视图观察此值并打开窗口
    @Published private(set) var mainWindowOpenRequest = 0

    private var micTask: Task<Void, Never>?
    /// 当前麦克风会话；开始时新建、收尾时置 nil。
    /// 对象身份即会话代号：terminate 后立刻重新开始时，旧任务以 `micSession === session`
    /// 判断自己是否已过期，过期则不再收尾（不会清掉新会话）
    private var micSession: MicSession?

    private var activeSession: ActiveSession?
    private var cancellables: Set<AnyCancellable> = []

    private let hotwordsStore: HotwordsStore
    private let diagnosticsStore: DiagnosticsStore
    private let historyStore: TranscriptionHistoryStore
    private let optionKeyMonitor: OptionKeyMonitor

    init(
        hotwordsStore: HotwordsStore,
        diagnosticsStore: DiagnosticsStore,
        historyStore: TranscriptionHistoryStore,
        optionKeyMonitor: OptionKeyMonitor
    ) {
        self.hotwordsStore = hotwordsStore
        self.diagnosticsStore = diagnosticsStore
        self.historyStore = historyStore
        self.optionKeyMonitor = optionKeyMonitor

        Self.removeLeftoverAudio()
        optionKeyMonitor.setTriggerKey(Self.smartModifierKeyFromDefaults())

        NotificationCenter.default.publisher(for: .smartOptionKeyStart)
            .sink { [weak self] _ in
                guard let self else { return }
                if Self.smartOptionKeyEnabledFromDefaults() {
                    self.startMicrophoneDictation()
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .smartOptionKeyStop)
            .sink { [weak self] _ in
                guard let self else { return }
                if Self.smartOptionKeyEnabledFromDefaults() {
                    self.stopMicrophoneDictation()
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                self.optionKeyMonitor.setTriggerKey(Self.smartModifierKeyFromDefaults())
            }
            .store(in: &cancellables)
    }

    /// 「即用」会话开始时让编辑器记下光标位置。窗口还没打开时没有编辑器响应，由第一段文字写入时定位
    func anchorInEditor(_ session: ActiveSession) {
        guard let editorRange = session.editorRange else { return }
        NotificationCenter.default.post(name: .beginTranscriptionSession, object: editorRange)
    }

    /// 组字期间改动编辑器会打断输入法，把拼音变成字母留在文中：写入前先等它上屏。
    /// 每次按键都会重新计时，只有长时间没有变化才放弃等待；任务取消时立即返回
    func waitForEditorComposition() async {
        var last: String?
        var deadline = ContinuousClock.now
        while let current = Self.editorMarkedText(), !Task.isCancelled {
            if current != last {
                last = current
                deadline = ContinuousClock.now + Self.compositionWaitLimit
            }
            guard ContinuousClock.now < deadline else { return }
            try? await Task.sleep(for: Self.compositionPollInterval)
        }
    }

    private static func editorMarkedText() -> String? {
        let query = EditorCompositionQuery()
        NotificationCenter.default.post(name: .queryEditorComposition, object: query)
        return query.markedText
    }

    func insertTranscriptionText(_ newText: String, into session: ActiveSession) {
        let chunk = session.displayText(newText)
        guard !chunk.isEmpty else { return }
        session.rawSessionText += chunk
        if session.insertionMode == .external {
            if session.route.chatPreset == nil, !InputInjector.inject(chunk) {
                reportPermissionDenied(.accessibility)
            }
        } else {
            let receipt = TranscriptionTextNotification(text: chunk, editorRange: session.editorRange)
            NotificationCenter.default.post(name: .insertTranscriptionText, object: nil, userInfo: ["notification": receipt])
            if receipt.writtenRange == nil { text += chunk }
        }
    }

    /// 六个客户端的 .done 均携带聚合全文。等流正常结束，截断错误可能在 .done 之后到达。
    func generatePolishedText(_ raw: String, preset: PolishedPreset) async throws -> String {
        try Task.checkCancellation()
        let provider = APIProvider.effectiveChatProvider
        guard let key = APIKeyResolver.resolve(for: provider) else {
            throw PolishError.missingKey(provider.displayName)
        }
        let client = ProviderFactory.makeTextEnhancementProvider(for: provider, apiKey: key.key, model: APIProvider.effectiveChatModel)
        let stream = client.streamEnhance(text: raw, mode: .polish(preset), instruction: nil,
                                          hotwords: hotwordsStore.isEnabled ? hotwordsStore.selectedWords() : [],
                                          options: EnhancementStreamOptions())
        var finalText: String?
        for try await event in stream {
            try Task.checkCancellation()
            if case .done(let text) = event { finalText = text }
        }
        try Task.checkCancellation()
        guard let finalText, !finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw EnhancementStreamError.emptyContent(finishReason: nil)
        }
        return finalText
    }

    func applyPolish(_ polished: String, to session: ActiveSession) async throws {
        let raw = session.rawSessionText
        guard polished != raw else { return }
        if let anchor = session.editorRange {
            await waitForEditorComposition()
            try Task.checkCancellation()
            do {
                try anchor.replace(raw, with: polished)
            } catch {
                // 只记原因和位置数字，不记听写内容
                Self.logger.error("整理稿未替换：\(error.rawValue, privacy: .public) \(anchor.editDetail, privacy: .public)")
                unappliedPolish = polished
                throw PolishError.notReplaced(error)
            }
            lastPolishedSession = LastPolishedSession(rawText: raw, polishedText: polished, timestamp: Date(), editorRange: anchor)
        }
        session.polishedText = polished
    }

    enum PolishError: LocalizedError {
        case notReplaced(SessionEditorRange.Failure)
        case missingKey(String)
        var errorDescription: String? {
            switch self {
            case .notReplaced(.edited): String(localized: "This dictation’s text was changed while you were dictating.")
            case .notReplaced(.composing): String(localized: "The input method still had unfinished text.")
            case .notReplaced(.editorClosed): String(localized: "The main window was closed during dictation.")
            case .notReplaced(.mismatch): String(localized: "The text in the editor doesn’t match the dictation.")
            case .missingKey(let provider): String(localized: "No API key for the \(provider) text model. Add one in Settings > Account.")
            }
        }
    }

    static func polishFailureText(_ error: Error) -> String {
        if case PolishError.notReplaced = error {
            String(localized: "Kept the verbatim text. The polished text wasn’t inserted: \(error.localizedDescription)")
        } else {
            String(localized: "Kept the verbatim text. Polishing failed: \(error.localizedDescription)")
        }
    }

    func restoreLastPolishedSession() {
        guard let snapshot = lastPolishedSession else { return }
        do {
            try snapshot.editorRange.replace(snapshot.polishedText, with: snapshot.rawText)
        } catch {
            errorMessage = String(localized: "The polished text was edited or can’t be found. You can click “Copy Verbatim” instead.")
            return
        }
        lastPolishedSession = nil
        errorMessage = nil
    }

    /// 只在会话写历史前调用一次，包括缺 Key、权限变化、停止及 ASR 中途失败。
    func beginBufferedDelivery(for session: ActiveSession?) -> Task<String?, Never>? {
        guard let session, let target = session.externalTarget, !session.outputText.isEmpty else { return nil }
        let text = session.outputText
        status = .finishing
        // 取消 ASR/Chat 后仍须交还原话；此任务独立于已取消的生成任务。
        return Task {
            do {
                try await InputInjector.injectBufferedText(text, target: target)
                return nil
            } catch {
                if case InputInjector.BufferedPasteError.permission = error { permissionIssue = .accessibility }
                return String(localized: "\(error.localizedDescription) The text is saved in History.")
            }
        }
    }

    /// 记录权限缺失。每个权限项每次启动只自动引导一次（登记到系统列表并
    /// 跳转设置页），之后只显示提示与手动入口，避免反复打断。
    /// autoGuide 为 false 时不跳转：用户刚在系统弹窗里点了「不允许」，立刻弹出设置页不合适
    private func reportPermissionDenied(_ pane: PrivacyPane, autoGuide: Bool = true) {
        errorMessage = pane.deniedMessage
        permissionIssue = pane
        if autoGuide, !Self.autoGuidedPanes.contains(pane) {
            Self.autoGuidedPanes.insert(pane)
            pane.requestAuthorization()
        }
    }

    private static var autoGuidedPanes: Set<PrivacyPane> = []

    func updateTranscriptionHypothesisText(_ newText: String, in session: ActiveSession) {
        guard session.insertionMode == .app else { return }
        let filteredText = session.displayText(newText)
        let notification = TranscriptionTextNotification(text: filteredText, editorRange: session.editorRange)
        let previous = session.displayedHypothesis
        notification.previousDocument = previous?.document
        notification.previousRange = previous?.range
        NotificationCenter.default.post(
            name: .updateTranscriptionHypothesisText,
            object: nil,
            userInfo: ["notification": notification]
        )
        if let range = notification.writtenRange {
            session.displayedHypothesis = (text, range)
        } else {
            // 窗口已关闭：在绑定模型保留原话。只有整份文档仍与回执一致才替换上一条临时文本。
            let range = previous.flatMap { $0.document.utf16.elementsEqual(text.utf16) ? $0.range : nil }
                ?? NSRange(location: text.utf16.count, length: 0)
            text = (text as NSString).replacingCharacters(in: range, with: filteredText)
            session.displayedHypothesis = (text, NSRange(location: range.location, length: filteredText.utf16.count))
        }
    }

    func commitTranscriptionHypothesisText(in session: ActiveSession) {
        guard session.insertionMode == .app else { return }
        NotificationCenter.default.post(
            name: .commitTranscriptionHypothesisText,
            object: session.editorRange
        )
        session.displayedHypothesis = nil
    }

    func resetTranscriptionHypothesisText() {
        let mode = activeSession?.insertionMode ?? Self.insertionModeFromDefaults()
        guard mode == .app else { return }
        NotificationCenter.default.post(
            name: .resetTranscriptionHypothesisText,
            object: nil
        )
    }

    func startMicrophoneDictation() {
        guard micTask == nil, !isFileTranscriptionActive else { return }
        isMicrophoneActive = true
        errorMessage = nil
        permissionIssue = nil
        unappliedPolish = nil
        micInfoText = nil
        diagnosticsStore.clear()
        micQueueDepth = 0
        micSegmentIndex = 0
        micAttempt = 0

        let client: TranscriptionProvider
        do {
            client = try ProviderFactory.makeTranscriptionProvider(model: APIProvider.selectedASRModel)
        } catch {
            status = .failed
            errorMessage = error.localizedDescription
            isMicrophoneActive = false
            return
        }

        // 从菜单栏或全局按键开始应用内听写时打开主窗口；挂载编辑器之前由模型接收文字。
        if Self.insertionModeFromDefaults() == .app, !isMainWindowOpen {
            mainWindowOpenRequest &+= 1
        }

        let output = ActiveSession(insertionMode: Self.insertionModeFromDefaults(), route: .configured(for: client.modelName))
        anchorInEditor(output)
        let session = MicSession()
        micSession = session
        let gate = session.failureGate
        let stopSignal = session.stopSignal

        micTask = Task {
            let wasAskedBefore = AVCaptureDevice.authorizationStatus(for: .audio) != .notDetermined
            let micPermissionGranted = await self.checkMicrophonePermission()
            guard self.micSession === session, !Task.isCancelled else { return }
            guard micPermissionGranted else {
                await MainActor.run {
                    guard self.micSession === session else { return }
                    self.status = .failed
                    self.reportPermissionDenied(.microphone, autoGuide: wasAskedBefore)
                    self.finishMicrophoneDictation(outcome: .failed, endedAt: Date(), error: self.errorMessage)
                }
                return
            }

            self.status = .recording
            SoundEffects.play(.startDictation)
            self.activeSession = output

            let audioDirectory = Self.audioRootDirectory.appendingPathComponent(output.id, isDirectory: true)
            let segmentSeconds = await MainActor.run { min(max(Self.micSegmentDurationSecondsFromDefaults(), 3), 28) }
            let silenceCutEnabled = await MainActor.run { Self.micSilenceCutEnabledFromDefaults() }
            let minSilenceSeconds = await MainActor.run { Self.micMinSilenceSecondsFromDefaults() }
            let silenceThresholdDecibels = await MainActor.run { Self.micSilenceThresholdDecibelsFromDefaults() }

            let recorder = AudioSegmentRecorder(
                outputDirectory: audioDirectory,
                logDirectory: Self.audioRootDirectory,
                segmentDurationSeconds: segmentSeconds,
                silenceCutEnabled: silenceCutEnabled,
                minSilenceSeconds: minSilenceSeconds,
                silenceThresholdDecibels: silenceThresholdDecibels
            )

            await MainActor.run {
                guard self.micSession === session else { return }
                session.recorder = recorder
            }

            let simulation = await MainActor.run {
                TranscriptionClient.Simulation(
                    isEnabled: Self.debugNetworkFailureSimulationEnabledFromDefaults(),
                    failureProbability: Self.debugNetworkFailureSimulationProbabilityFromDefaults()
                )
            }
            await sharedUpdateSimulation(simulation)

            let buffer = SegmentURLBuffer(maxBuffered: 60)

            let captureTask = Task {
                do {
                    let segmentStream = try await recorder.start()
                    // 启动期间（权限检查、engine 启动）到达的停止请求：当时 recorder 还没就绪或
                    // stop() 因 isRunning=false 空转，这里补一次，否则按住说话快速松手后录音停不下来。
                    // 会话已过期（被 terminate 或已开始新会话）时本 recorder 同样要停
                    if await MainActor.run(body: { session.isStopping || self.micSession !== session }) {
                        await recorder.stop()
                    }
                    for try await segmentURL in segmentStream {
                        if Task.isCancelled { break }

                        let accepted = await buffer.push(segmentURL)
                        let depth = await buffer.count
                        await MainActor.run {
                            guard self.micSession === session else { return }
                            self.micQueueDepth = depth
                            self.micInfoText = self.microphoneInfoText(queueDepth: depth)
                        }

                        if !accepted {
                            await stopSignal.requestStop()
                            await MainActor.run {
                                guard self.micSession === session else { return }
                                self.status = .failed
                                session.captureError = String(localized: "The buffer is full, so recording stopped")
                                self.errorMessage = String(localized: "The buffer is full, so recording stopped")
                                session.isStopping = true
                                self.micInfoText = self.microphoneInfoText(queueDepth: depth)
                            }
                            await recorder.stop()
                            break
                        }
                    }
                } catch {
                    await stopSignal.requestStop()
                    await MainActor.run {
                        guard self.micSession === session else { return }
                        self.status = .failed
                        session.captureError = error.localizedDescription
                        self.errorMessage = error.localizedDescription
                        session.isStopping = true
                    }
                }
                await buffer.finish()
            }

            var confirmedText = await MainActor.run { self.text }
            let sessionInsertionMode = output.insertionMode

            var segmentIndex = 0
            var shouldEndAll = false

            while let segmentURL = await buffer.next() {
                if Task.isCancelled { break }
                segmentIndex += 1

                let depth = await buffer.count
                let isStopping = await stopSignal.isStopRequested()
                await MainActor.run {
                    guard self.micSession === session else { return }
                    self.micQueueDepth = depth
                    self.micSegmentIndex = segmentIndex
                    self.micAttempt = 0
                    self.status = isStopping ? .finishing : .uploading
                    // 录音链路已出错时保留错误提示，剩余段照常转写完
                    self.errorMessage = session.captureError
                    self.micInfoText = self.microphoneInfoText(queueDepth: depth)
                }

                let useStreamMode = Self.useStreamModeFromDefaults()
                let promptSuffixLimit = useStreamMode ? 600 : 2000
                let prompt = String(confirmedText.suffix(promptSuffixLimit))
                let hotwords = await MainActor.run { self.hotwordsStore.isEnabled ? self.hotwordsStore.selectedWords() : [] }
                let confirmedTextAtSegmentStart = confirmedText
                if sessionInsertionMode == .app {
                    await MainActor.run {
                        guard self.micSession === session else { return }
                        self.resetTranscriptionHypothesisText()
                    }
                }

                var currentSegmentText = ""
                var attempt = 0
                var shouldProceedToNextSegment = false
                // 跨重试保留的插入水位（已插入目标应用 / 已追加会话记录的有效文本长度）：
                // 自动重试会重新收到同段文本，以水位为基准续传，避免整段重复插入。
                // 外部流式模式下 .delta/.complete 不插入、定稿时按水位补插——
                // StepFun 的 done 事件解析为 [.complete, .done]，单一水位即可防双插
                var insertedLength = 0

                // 局部函数不继承外层闭包的 MainActor 隔离，需显式标注
                @MainActor func insertIncrement(_ effectiveSegmentText: String) {
                    guard self.micSession === session, effectiveSegmentText.count > insertedLength else { return }
                    let newText = String(effectiveSegmentText.dropFirst(insertedLength))
                    insertedLength = effectiveSegmentText.count
                    if sessionInsertionMode == .app {
                        // 应用内的编辑器显示走假设文本，这里只追加会话记录
                        output.rawSessionText += output.displayText(newText)
                    } else {
                        self.insertTranscriptionText(newText, into: output)
                    }
                }

                // .delta / .complete 的临时显示：应用内刷新假设文本；
                // 外部整句模式即时插入增量；外部流式模式等定稿（不做无用计算）
                @MainActor func showProvisionalSegment() async {
                    guard self.micSession === session else { return }
                    let effective = Self.segmentEffectiveText(segment: currentSegmentText, confirmedPrefix: confirmedTextAtSegmentStart)
                    output.provisionalText = output.displayText(effective)
                    if sessionInsertionMode == .app {
                        // provisionalText 已先记下：等待期间被终止时，由 terminate 写入编辑器和历史
                        await self.waitForEditorComposition()
                        guard self.micSession === session else { return }
                        self.updateTranscriptionHypothesisText(effective, in: output)
                    } else if !useStreamMode, output.route.chatPreset == nil {
                        insertIncrement(Self.segmentEffectiveText(segment: currentSegmentText, confirmedPrefix: confirmedTextAtSegmentStart))
                    }
                }

                // 段落定稿：.done / 流正常结束 / 失败后「停止」「跳过」四处共用
                @MainActor func commitCurrentSegment() async {
                    if sessionInsertionMode == .app { await self.waitForEditorComposition() }
                    guard self.micSession === session else { return }
                    output.provisionalText = ""
                    let effectiveSegmentText = Self.segmentEffectiveText(segment: currentSegmentText, confirmedPrefix: confirmedTextAtSegmentStart)

                    if sessionInsertionMode == .app {
                        self.updateTranscriptionHypothesisText(effectiveSegmentText, in: output)
                        self.commitTranscriptionHypothesisText(in: output)
                    }
                    insertIncrement(effectiveSegmentText)

                    // 累积上下文 = 段首确认文本 + 本段有效文本，与实际插入保持一致。
                    // 不再对全会话做 mergeKeepingExisting：其 contains 判断会漏记说话人
                    // 真实的重复（插入了却不进上下文），且每段 O(会话长度)。
                    // 空结果（如重试后 .done 未带文本）不覆盖上一轮已定稿的内容
                    if !effectiveSegmentText.isEmpty {
                        confirmedText = confirmedTextAtSegmentStart + effectiveSegmentText
                    }
                    currentSegmentText = ""
                }

                let shouldDropOnce = await MainActor.run { Self.debugDropConnectionOnceFromDefaults() }
                var injected = false

                while !shouldProceedToNextSegment {
                    if Task.isCancelled { break }
                    attempt += 1
                    let isStopping = await stopSignal.isStopRequested()
                    await MainActor.run {
                        guard self.micSession === session else { return }
                        self.micAttempt = attempt
                        self.status = isStopping ? .finishing : ((attempt == 1) ? .recognizing : .buffering)
                        self.micInfoText = self.microphoneInfoText(queueDepth: depth)
                    }

                    var candidateText = ""
                    let startedAt = Date()
                    var firstDeltaAt: Date?
                    let requestID = UUID().uuidString
                    let fileName = segmentURL.lastPathComponent
                    let sizeBytes = Self.fileSizeBytes(url: segmentURL)

                    do {
                        for try await event in client.streamTranscriptionEvents(
                            fileURL: segmentURL,
                            requestID: requestID,
                            prompt: prompt,
                            hotwords: hotwords,
                            useStream: useStreamMode, useNativeCleanMode: output.route == .native
                        ) {
                            if Task.isCancelled { break }
                            switch event {
                            case .delta(let delta):
                                if firstDeltaAt == nil { firstDeltaAt = Date() }
                                // Z.AI / StepFun 的 delta 均为纯增量（抓包确认），直接拼接；
                                // 重叠合并会把叠字（「走走走」「谢谢谢谢」）当重叠吞掉
                                candidateText += delta
                                currentSegmentText = candidateText
                                await showProvisionalSegment()

                                if shouldDropOnce, !injected, !currentSegmentText.isEmpty {
                                    injected = true
                                    UserDefaults.standard.set(false, forKey: "debugDropConnectionOnce")
                                    throw URLError(.networkConnectionLost)
                                }

                            case .complete(let text):
                                if firstDeltaAt == nil { firstDeltaAt = Date() }
                                currentSegmentText = text
                                await showProvisionalSegment()

                            case .done:
                                await commitCurrentSegment()
                            }
                        }

                        if !currentSegmentText.isEmpty {
                            await commitCurrentSegment()
                        }

                        let endedAt = Date()
                        await MainActor.run {
                            guard self.micSession === session else { return }
                            self.diagnosticsStore.append(
                                DictationDiagnosticEntry(
                                    id: UUID().uuidString,
                                    kind: "microphone",
                                    segmentIndex: segmentIndex,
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
                            // 本段经自动重试后成功：清掉重试期间的网络错误提示，
                            // 否则会以「完成」+ 残留红字收尾（录音链路错误独立保留）
                            if attempt > 1 {
                                self.errorMessage = session.captureError
                            }
                        }

                        shouldProceedToNextSegment = true
                    } catch {
                        if Task.isCancelled { break }

                        let retryable = sharedIsRetryableError(error)
                        let shouldAutoRetry = retryable && attempt < 30

                        let endedAt = Date()
                        let errorText = error.localizedDescription
                        await MainActor.run {
                            guard self.micSession === session else { return }
                            self.diagnosticsStore.append(
                                DictationDiagnosticEntry(
                                    id: UUID().uuidString,
                                    kind: "microphone",
                                    segmentIndex: segmentIndex,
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
                            await MainActor.run {
                                guard self.micSession === session else { return }
                                self.status = .buffering
                                self.errorMessage = error.localizedDescription
                            }
                            let delay = sharedRetryDelayNanoseconds(attempt: attempt)
                            try? await Task.sleep(nanoseconds: delay)
                            continue
                        }

                        // 不可重试（如 Key 失效）：不再录新内容，已录的段仍可选择继续处理。
                        // 须先停下录音再进入等待处理：只发停止信号录音器不会停，
                        // 而进入等待后再 await 会漏掉用户此时的点击
                        if !retryable {
                            await stopSignal.requestStop()
                            session.isStopping = true
                            await recorder.stop()
                        }

                        await MainActor.run {
                            guard self.micSession === session else { return }
                            self.status = .waitingDecision
                            self.errorMessage = error.localizedDescription
                            self.micInfoText = self.microphoneInfoText(queueDepth: depth)
                        }

                        guard self.micSession === session, !Task.isCancelled else { break }
                        let decision = await gate.wait()
                        switch decision {
                        case .stop:
                            await stopSignal.requestStop()
                            await recorder.stop()
                            if !currentSegmentText.isEmpty {
                                await commitCurrentSegment()
                            }
                            shouldProceedToNextSegment = true
                            captureTask.cancel()
                            await buffer.finish()
                            shouldEndAll = true
                        case .continueSkipSegment:
                            if !currentSegmentText.isEmpty {
                                await commitCurrentSegment()
                            }

                            let isStopping = await stopSignal.isStopRequested()
                            await MainActor.run {
                                guard self.micSession === session else { return }
                                self.errorMessage = nil
                                self.status = isStopping ? .finishing : .recording
                                self.micInfoText = self.microphoneInfoText(queueDepth: depth)
                            }
                            shouldProceedToNextSegment = true
                        }
                    }
                }

                let depthAfter = await buffer.count
                let isStoppingAfter = await stopSignal.isStopRequested()
                await MainActor.run {
                    // 已被 terminate（会话已收尾）：不再改写状态，否则会卡在「收尾中」
                    guard self.micSession === session else { return }
                    self.status = isStoppingAfter ? .finishing : .recording
                    self.micInfoText = self.microphoneInfoText(queueDepth: depthAfter)
                }

                // 段已处理完（成功/跳过/停止）：删掉本地录音文件（用户原始语音，不应留在 tmp）
                try? FileManager.default.removeItem(at: segmentURL)

                if shouldEndAll { break }
            }

            captureTask.cancel()
            // 录音器可能还在启动或写最后一段，等它停下再删；不阻塞本次收尾和下一次听写
            Task {
                await captureTask.value
                await recorder.stop()
                try? FileManager.default.removeItem(at: audioDirectory)
            }

            if Task.isCancelled {
                await MainActor.run {
                    guard self.micSession === session else { return }
                    self.finishMicrophoneDictation(outcome: .cancelled, endedAt: Date(), error: nil)
                }
                return
            }

            guard self.micSession === session else { return }
            if let failure = session.captureError ?? (shouldEndAll ? self.errorMessage : nil) {
                self.finishMicrophoneDictation(outcome: .failed, endedAt: Date(), error: failure)
                return
            }
            await self.completeTranscription(output, session: session)
        }

        optionKeyMonitor.updateRecordingState(true)
    }

    private func completeTranscription(_ output: ActiveSession, session: MicSession) async {
        guard micSession === session else { return }
        let endedAt = Date()
        if let preset = output.route.chatPreset, !output.rawSessionText.isEmpty {
            status = .polishing
            micInfoText = nil
            do {
                let result = try await generatePolishedText(output.rawSessionText, preset: preset)
                guard micSession === session else { return }
                try Task.checkCancellation()
                try await applyPolish(result, to: output)
            } catch {
                guard micSession === session else { return }
                finishMicrophoneDictation(outcome: .failed, endedAt: endedAt,
                                           error: Self.polishFailureText(error))
                return
            }
        }
        finishMicrophoneDictation(outcome: .success, endedAt: endedAt, error: nil)
    }

    func resolveFailureDecision(_ decision: DictationFailureDecision) async {
        await micSession?.failureGate.resolve(decision)
    }

    func stopMicrophoneDictation() {
        // 未在听写（如按住说话时缺 API Key 启动失败后松手）：不进入「停止中」、不播停止音
        guard micSession != nil else { return }
        if status == .polishing {
            terminateMicrophoneDictation()
            return
        }
        if status == .recording || status == .uploading || status == .recognizing || status == .buffering {
            status = .finishing
        }
        SoundEffects.play(.stopDictation)
        micSession?.requestStop()
    }

    func terminateMicrophoneDictation() {
        guard micSession != nil else { return }
        let error = status == .polishing ? String(localized: "Kept the verbatim text. Polishing failed: \(String(localized: "Polishing was canceled."))") : nil
        if let output = activeSession, output.insertionMode == .app || output.route.chatPreset != nil,
           !output.provisionalText.isEmpty {
            output.rawSessionText += output.provisionalText
            // 正在等输入法上屏时，这段文字还没显示到编辑器
            updateTranscriptionHypothesisText(output.provisionalText, in: output)
            commitTranscriptionHypothesisText(in: output)
            output.provisionalText = ""
        }
        micSession?.requestStop()
        micTask?.cancel()

        // finish 置空 micSession 即作废本会话：被取消的 micTask 收尾时不再二次 finish
        // （否则多记一条空的「已取消」历史，或在已开始的新会话上清掉 micTask）
        finishMicrophoneDictation(outcome: .cancelled, endedAt: Date(), error: error)
    }

    private func finishMicrophoneDictation(outcome: TranscriptionRecord.Outcome, endedAt: Date, error: String?) {
        // 同步取得唯一收尾权，使旧 ASR 回调和重复停止失效。粘贴结束前仍占用 micTask。
        guard micSession != nil else { return }
        micSession = nil
        let session = activeSession
        if let delivery = beginBufferedDelivery(for: session) {
            micTask = Task {
                let deliveryError = await delivery.value
                completeMicrophoneHistory(session, outcome: outcome, endedAt: endedAt, error: error, deliveryError: deliveryError)
            }
        } else {
            completeMicrophoneHistory(session, outcome: outcome, endedAt: endedAt, error: error, deliveryError: nil)
        }
    }

    private func completeMicrophoneHistory(_ session: ActiveSession?, outcome: TranscriptionRecord.Outcome,
                                           endedAt: Date, error: String?, deliveryError: String?) {
        let startedAt = session?.startedAt ?? endedAt
        let error = [error, deliveryError].compactMap { $0 }.joined(separator: " ")
        let failure = error.isEmpty ? nil : error
        if let failure { errorMessage = failure }
        let outcome = deliveryError == nil ? outcome : .failed
        let text = session?.outputText ?? ""
        let wordCount = TextMetrics.wordCount(from: text)
        let durationSeconds = max(0, endedAt.timeIntervalSince(startedAt))

        if wordCount > 0 || session?.polishedText != nil || outcome != .success {
            historyStore.add(
                TranscriptionRecord(
                    id: session?.id ?? UUID().uuidString,
                    source: .microphone,
                    insertionMode: session?.insertionMode ?? Self.insertionModeFromDefaults(),
                    startedAt: startedAt,
                    endedAt: endedAt,
                    durationSeconds: durationSeconds,
                    wordCount: wordCount,
                    text: text,
                    rawText: session?.polishedText == nil ? nil : session?.rawSessionText,
                    outcome: outcome,
                    error: failure,
                    fileName: nil,
                    fileSizeBytes: nil
                )
            )
        }

        micTask = nil
        isMicrophoneActive = false
        optionKeyMonitor.updateRecordingState(false)
        micInfoText = nil
        micQueueDepth = 0
        micSegmentIndex = 0
        micAttempt = 0
        switch outcome {
        case .success: status = .done
        case .failed: status = .failed
        case .cancelled: status = .idle
        }
        activeSession = nil
    }

    /// 录音临时目录：根目录只放 recorder.log，每次听写的分段音频各用一个子目录，互不影响
    private static let audioRootDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("R-ASR-Dictation", isDirectory: true)

    /// 清掉上次异常退出时没删的录音。只在启动时同步执行：此时本实例没有任何会话，不会误删正在录的音频。
    /// 本地编译版与 /Applications 版共用临时目录，另一个实例开着时可能正在录音，跳过不清
    private static func removeLeftoverAudio() {
        if let bundleID = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains(where: { $0 != .current }) { return }
        let items = (try? FileManager.default.contentsOfDirectory(at: audioRootDirectory, includingPropertiesForKeys: nil)) ?? []
        for item in items where !item.lastPathComponent.hasPrefix("recorder.log") {
            try? FileManager.default.removeItem(at: item)
        }
    }

    private func checkMicrophonePermission() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    private func microphoneInfoText(queueDepth: Int) -> String? {
        var parts: [String] = []
        if micSession?.isStopping == true { parts.append(String(localized: "Stopping")) }
        if micSegmentIndex > 0 { parts.append(String(localized: "Segment \(micSegmentIndex)")) }
        if micAttempt > 0 { parts.append(String(localized: "Attempt \(micAttempt)")) }
        parts.append(String(localized: "Queue: \(queueDepth)"))
        return parts.joined(separator: " · ")
    }

    /// 一次麦克风会话的控制状态：开始时整体新建、收尾时整体丢弃，不再逐字段重置
    @MainActor
    private final class MicSession {
        let failureGate = DictationFailureGate()
        let stopSignal = DictationStopSignal()
        /// 录音器在会话任务内创建（权限检查之后），此前为 nil
        var recorder: AudioSegmentRecorder?
        /// 录音链路（capture 侧）的错误：段处理循环会改写 status/errorMessage，须独立记录
        var captureError: String?
        var isStopping = false

        func requestStop() {
            isStopping = true
            // 先捕获引用：会话可能在异步 Task 运行前就被收尾，
            // 跳过 stop 会导致旧 engine/tap 不拆除（影响下一次会话的设备占用）
            let recorder = recorder
            let stopSignal = stopSignal
            let failureGate = failureGate
            Task {
                await recorder?.stop()
            }
            Task {
                await stopSignal.requestStop()
                await failureGate.resolve(.stop)
            }
        }
    }

    // MARK: - 段文本合并与回声剔除

    /// 段文本相对确认前缀的「有效新增部分」：剔除模型对已确认文本的回声。
    ///
    /// 麦克风分段之间音频不重叠，跨段的重复只可能来自模型回声或说话人
    /// 真实的重复；以 `minimumEchoLength` 为界区分两者：
    /// - 段整体逐字出现在确认文本尾部窗口内且够长 → 整段回声，丢弃；
    /// - 段首与确认文本尾部（归一化后）对齐够长 → 剥离回声前缀；
    /// - 更短的重复视为真实说话内容保留——窗口内重复的「好的。」、
    ///   段首恰与上段末字相同（「…吃饭了」+「了解」）都不再丢字。
    /// 字面的尾部重叠同时也是归一化重叠，由 strippingEchoPrefix 一并处理，
    /// 不再经 mergeKeepingExisting（其 1 字符重叠/任意长度包含正是吞字来源）。
    ///
    /// 性能：回声只可能对上确认文本的**尾部**，故仅取尾部窗口（≥ 2× 段长）
    /// 参与计算，每条 delta 的成本与段长同阶而非会话长度。
    /// `suffix(_:)` 从串尾倒数，不需要先取 `.count`（后者是全串遍历）。
    ///
    /// 窗口化的行为取舍：段内容逐字等于确认文本中比窗口
    /// 更深处的旧文时，会作为新增插入（一次性重复）而非被吞掉——静默丢文本
    /// 比可见可删的偶发重复更糟；prompt 尾部回声（常见形态）仍在窗口内剥离。
    private static func segmentEffectiveText(segment: String, confirmedPrefix: String) -> String {
        let segmentLength = segment.count
        let confirmedWindow = String(confirmedPrefix.suffix(max(segmentLength * 2, 64)))
        if segmentLength >= minimumEchoLength, confirmedWindow.contains(segment) {
            return ""
        }
        return strippingEchoPrefix(segment, confirmed: confirmedWindow)
    }

    /// 判定为回声所需的最小匹配长度：字面合并与归一化剥离共用，
    /// 足够大以免误伤说话人真实的重复表述
    private static let minimumEchoLength = 16

    /// 模型偶发复述 prompt 里的已确认文本（回声），且复述常带标点/空格级差异，
    /// mergeKeepingExisting 的字面精确重叠接不住。这里把段首与已确认文本尾部
    /// 归一化（忽略标点/符号/空白）后**同向**对齐：段首归一化前缀与已确认
    /// 归一化尾部完全一致且长度达到阈值时，从段首剥离这段回声——阈值足够大，
    /// 避免误伤说话人真实的重复表述。
    private static func strippingEchoPrefix(
        _ segment: String,
        confirmed: String
    ) -> String {
        guard !segment.isEmpty, !confirmed.isEmpty else { return segment }

        let confirmedChars = Array(confirmed)
        let segmentChars = Array(segment)

        // 归一化：剔除标点/符号/空白，并记录每个归一化字符在原字符串中的位置
        var normalizedConfirmed: [Character] = []
        for char in confirmedChars where !isIgnorableInEchoAlignment(char) {
            normalizedConfirmed.append(char)
        }
        var normalizedSegment: [Character] = []
        var segmentCharIndexes: [Int] = []
        for (index, char) in segmentChars.enumerated() where !isIgnorableInEchoAlignment(char) {
            normalizedSegment.append(char)
            segmentCharIndexes.append(index)
        }
        guard normalizedConfirmed.count >= minimumEchoLength, !normalizedSegment.isEmpty else { return segment }

        // 从最长匹配向下找：段首归一化前 L 字 == 已确认归一化尾部 L 字
        let maxMatchLength = min(normalizedSegment.count, normalizedConfirmed.count)
        var matchedLength = 0
        for length in stride(from: maxMatchLength, through: minimumEchoLength, by: -1) {
            let segmentPrefix = normalizedSegment[0..<length]
            let confirmedSuffix = normalizedConfirmed[(normalizedConfirmed.count - length)...]
            if segmentPrefix.elementsEqual(confirmedSuffix) {
                matchedLength = length
                break
            }
        }
        guard matchedLength > 0 else { return segment }

        // 剥到回声在原段中的结束位置，其后紧邻的标点/空白一并剥离
        var echoEnd = matchedLength < segmentCharIndexes.count
            ? segmentCharIndexes[matchedLength]
            : segmentChars.count
        while echoEnd < segmentChars.count, isIgnorableInEchoAlignment(segmentChars[echoEnd]) {
            echoEnd += 1
        }
        return String(segmentChars[echoEnd...])
    }

    private static func isIgnorableInEchoAlignment(_ character: Character) -> Bool {
        character.isPunctuation || character.isWhitespace || character.isSymbol || character.isNewline
    }

    private static func fileSizeBytes(url: URL) -> Int? {
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            if let size = attrs[.size] as? NSNumber { return size.intValue }
            return nil
        } catch {
            return nil
        }
    }

    private static func insertionModeFromDefaults() -> InsertionMode {
        if let raw = UserDefaults.standard.string(forKey: "insertionMode"),
           let mode = InsertionMode(rawValue: raw) {
            return mode
        }
        return .app
    }

    private static func smartOptionKeyEnabledFromDefaults() -> Bool {
        if UserDefaults.standard.object(forKey: "smartOptionKeyEnabled") == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: "smartOptionKeyEnabled")
    }

    private static func smartModifierKeyFromDefaults() -> SmartModifierKey {
        if let raw = UserDefaults.standard.string(forKey: "smartModifierKey"),
           let key = SmartModifierKey(rawValue: raw) {
            return key
        }
        return .optionAny
    }

    private static func micSegmentDurationSecondsFromDefaults() -> Double {
        let value = UserDefaults.standard.double(forKey: "micSegmentDurationSeconds")
        return value > 0 ? value : 8
    }

    private static func micSilenceCutEnabledFromDefaults() -> Bool {
        if UserDefaults.standard.object(forKey: "micSilenceCutEnabled") == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: "micSilenceCutEnabled")
    }

    private static func micSilenceThresholdDecibelsFromDefaults() -> Double {
        let value = UserDefaults.standard.double(forKey: "micSilenceThresholdDecibels")
        return value != 0 ? value : -45
    }

    private static func micMinSilenceSecondsFromDefaults() -> Double {
        let value = UserDefaults.standard.double(forKey: "micMinSilenceSeconds")
        return value > 0 ? value : 0.18
    }

    private static func useStreamModeFromDefaults() -> Bool {
        if UserDefaults.standard.object(forKey: "useStreamMode") == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: "useStreamMode")
    }

    private static func debugNetworkFailureSimulationEnabledFromDefaults() -> Bool {
        if UserDefaults.standard.object(forKey: "debugNetworkFailureSimulationEnabled") == nil {
            return false
        }
        return UserDefaults.standard.bool(forKey: "debugNetworkFailureSimulationEnabled")
    }

    private static func debugNetworkFailureSimulationProbabilityFromDefaults() -> Double {
        UserDefaults.standard.double(forKey: "debugNetworkFailureSimulationProbability")
    }

    private static func debugDropConnectionOnceFromDefaults() -> Bool {
        UserDefaults.standard.bool(forKey: "debugDropConnectionOnce")
    }
}
