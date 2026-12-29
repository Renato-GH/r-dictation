@preconcurrency import AVFoundation
import Foundation

// MARK: - Audio Writer Actor

private actor AudioWriterActor {
    private var audioFile: AVAudioFile?
    private var currentSegmentURL: URL?
    private var framesWritten: AVAudioFramePosition = 0
    private var silentFrameStreak: AVAudioFramePosition = 0
    private var hasNonSilentFramesInSegment: Bool = false
    private var segmentPeakDecibels: Double = -.infinity
    private var continuation: AsyncThrowingStream<URL, Error>.Continuation?

    private let outputDirectory: URL
    private let segmentFrameLimit: AVAudioFramePosition
    private let segmentHardFrameLimit: AVAudioFramePosition
    private let outputSampleRate: Double
    private let silenceCutEnabled: Bool
    private let silenceCutConfig: AudioSegmentRecorder.SilenceCutConfig
    private let log: (@Sendable (String) -> Void)?

    init(
        outputDirectory: URL,
        segmentFrameLimit: AVAudioFramePosition,
        segmentHardFrameLimit: AVAudioFramePosition,
        outputSampleRate: Double,
        silenceCutEnabled: Bool,
        silenceCutConfig: AudioSegmentRecorder.SilenceCutConfig,
        continuation: AsyncThrowingStream<URL, Error>.Continuation?,
        log: (@Sendable (String) -> Void)? = nil
    ) {
        self.outputDirectory = outputDirectory
        self.segmentFrameLimit = segmentFrameLimit
        self.segmentHardFrameLimit = segmentHardFrameLimit
        self.outputSampleRate = outputSampleRate
        self.silenceCutEnabled = silenceCutEnabled
        self.silenceCutConfig = silenceCutConfig
        self.continuation = continuation
        self.log = log
    }

    func startNewSegment() throws {
        let url = outputDirectory.appendingPathComponent("segment-\(UUID().uuidString).wav")
        currentSegmentURL = url

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: outputSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: true,
        ]

        audioFile = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatInt16, interleaved: false)
        framesWritten = 0
        silentFrameStreak = 0
        hasNonSilentFramesInSegment = false
        segmentPeakDecibels = -.infinity
    }

    func writeChunk(_ chunk: AVAudioPCMBuffer, isSilent: Bool, peakDecibels: Double) async throws -> URL? {
        guard let audioFile else { return nil }

        if isSilent {
            silentFrameStreak += AVAudioFramePosition(chunk.frameLength)
        } else {
            silentFrameStreak = 0
            hasNonSilentFramesInSegment = true
        }
        segmentPeakDecibels = max(segmentPeakDecibels, peakDecibels)

        try audioFile.write(from: chunk)
        framesWritten += AVAudioFramePosition(chunk.frameLength)

        if framesWritten >= segmentHardFrameLimit || shouldCutSegment() {
            // finalize 后无论段是否被丢弃（纯静音删除），都必须重开新段。
            // 否则 audioFile 停留在 nil，后续所有 writeChunk 在入口 guard 处
            // 静默丢弃数据——表现为长静音后恢复说话"不吐字"
            let completed = finalizeSegment()
            try startNewSegment()
            return completed
        }

        return nil
    }

    private func shouldCutSegment() -> Bool {
        // 基本条件：达到帧限制
        if framesWritten >= segmentFrameLimit {
            return true
        }

        // 未启用静音切分或不满足采样率条件时，仅检查帧限制
        guard silenceCutEnabled, outputSampleRate > 0 else {
            return false
        }

        let minSilenceFrames = AVAudioFramePosition(outputSampleRate * silenceCutConfig.minSilenceSeconds)
        let beforeWindowFrames = AVAudioFramePosition(outputSampleRate * silenceCutConfig.windowBeforeSeconds)

        let maxAfterSeconds = max(0.0, 30.0 - (Double(segmentFrameLimit) / outputSampleRate))
        let afterWindowSeconds = min(silenceCutConfig.windowAfterSeconds, maxAfterSeconds)
        let afterWindowFrames = AVAudioFramePosition(outputSampleRate * afterWindowSeconds)

        let earliestFrames = max(0, segmentFrameLimit - beforeWindowFrames)
        let latestFrames = min(segmentHardFrameLimit, segmentFrameLimit + afterWindowFrames)

        // 达到硬限制
        if framesWritten >= latestFrames {
            return true
        }

        // 未达到最早切分点
        if framesWritten < earliestFrames {
            return false
        }

        // 静音时间不足
        guard silentFrameStreak >= minSilenceFrames else {
            return false
        }

        // 在目标帧数之前，需要有非静音帧才能切分
        if framesWritten < segmentFrameLimit, !hasNonSilentFramesInSegment {
            return false
        }

        return true
    }

    private func finalizeSegment() -> URL? {
        let framesAtFinalize = framesWritten
        let peakAtFinalize = segmentPeakDecibels
        audioFile = nil
        let url = currentSegmentURL
        currentSegmentURL = nil
        framesWritten = 0
        silentFrameStreak = 0

        // 如果整段都是静音，返回 nil 跳过该段（不上传到 API）
        guard hasNonSilentFramesInSegment else {
            // 删除静音文件，避免占用磁盘空间
            if let url = url {
                try? FileManager.default.removeItem(at: url)
            }
            // peak 接近 -180dB = 数据全零；-60~-46dB = 极低电平；> -45dB = 判定异常
            log?("dropped silent segment: peak=\(String(format: "%.1f", peakAtFinalize))dB frames=\(framesAtFinalize) duration=\(String(format: "%.1f", Double(framesAtFinalize) / outputSampleRate))s")
            hasNonSilentFramesInSegment = false
            return nil
        }

        hasNonSilentFramesInSegment = false
        return url
    }

    func finalizeCurrent() -> URL? {
        finalizeSegment()
    }

    func yieldSegment(_ url: URL) {
        continuation?.yield(url)
    }

    func finish() {
        continuation?.finish()
        continuation = nil
    }

    func finish(throwing error: Error) {
        continuation?.finish(throwing: error)
        continuation = nil
    }

    func getRemainingFrames() -> AVAudioFramePosition {
        max(0, segmentHardFrameLimit - framesWritten)
    }
}

// MARK: - Audio Segment Recorder

final class AudioSegmentRecorder: @unchecked Sendable {
    enum RecorderError: LocalizedError {
        case microphonePermissionDenied
        case missingInputNode

        var errorDescription: String? {
            switch self {
            case .microphonePermissionDenied:
                PrivacyPane.microphone.deniedMessage
            case .missingInputNode:
                String(localized: "Can’t access the microphone input")
            }
        }
    }

    // 音频引擎操作队列
    private let audioQueue = DispatchQueue(label: "io.github.renato-gh.R-ASR-Dictation.audio-engine", qos: .userInteractive)
    private let processingQueue = DispatchQueue(label: "io.github.renato-gh.R-ASR-Dictation.audio-processing", qos: .userInitiated)

    private let engine = AVAudioEngine()
    nonisolated(unsafe) private var isStopping: Bool = false
    nonisolated(unsafe) private var isRunning: Bool = false
    /// 处理 Task 已消费完音频流（stateLock 保护）：stop 须等积压缓冲写完再 finalize
    nonisolated(unsafe) private var isProcessingDrained: Bool = true
    nonisolated private static let recorderLogMaxBytes = 2 * 1024 * 1024
    nonisolated private static let drainPollInterval: Duration = .milliseconds(20)
    /// 排空等待上限：处理链路深度挂起（watchdog 场景）时不能让 stop 永久阻塞
    nonisolated private static let drainTimeout: Duration = .seconds(1)
    private let stateLock = NSLock()
    nonisolated(unsafe) private var continuation: AsyncThrowingStream<URL, Error>.Continuation?
    nonisolated(unsafe) private var audioBufferContinuation: AsyncThrowingStream<AVAudioPCMBuffer, Error>.Continuation?
    nonisolated(unsafe) private var writer: AudioWriterActor?
    nonisolated(unsafe) private var tapBufferCount: UInt64 = 0

    // 消费侧计数：watchdog 用它和 tapBufferCount 对比，判断处理链路是否停滞
    private let processingCounterLock = NSLock()
    nonisolated(unsafe) private var processedBufferCount: UInt64 = 0
    nonisolated(unsafe) private var watchdogTask: Task<Void, Never>?
    /// AVAudioEngineConfigurationChange 观察者（stateLock 保护）
    nonisolated(unsafe) private var configChangeObserver: (any NSObjectProtocol)?

    // 落盘日志：录音链路的排查证据（logDirectory/recorder.log）
    private let recorderLogLock = NSLock()
    nonisolated(unsafe) private var logHandle: FileHandle?

    // 用于无锁访问的 continuation 副本（仅在音频线程中使用）
    nonisolated(unsafe) private var unsafeAudioBufferContinuation: AsyncThrowingStream<AVAudioPCMBuffer, Error>.Continuation?

    // 缓冲区格式（用于快速复制）
    nonisolated(unsafe) private var bufferFormat: AVAudioFormat?

    /// 分段音频目录，每次听写各用一个，结束后整体删除
    private let outputDirectory: URL
    /// 日志目录，跨会话保留；须是 outputDirectory 的上级，由 start() 一并创建
    private let logDirectory: URL
    private let segmentDurationSeconds: Double
    private let maxSegmentDurationSeconds: Double = 30
    private let silenceCutEnabled: Bool
    private let silenceCutConfig: SilenceCutConfig

    struct SilenceCutConfig: Sendable {
        var windowBeforeSeconds: Double
        var windowAfterSeconds: Double
        var minSilenceSeconds: Double
        var silenceThresholdDecibels: Double

        static let `default` = Self(
            windowBeforeSeconds: 1.0,
            windowAfterSeconds: 1.5,
            minSilenceSeconds: 0.18,
            silenceThresholdDecibels: -45.0
        )
    }

    init(
        outputDirectory: URL,
        logDirectory: URL,
        segmentDurationSeconds: Double = 28,
        silenceCutEnabled: Bool = true,
        silenceWindowBeforeSeconds: Double = 1.0,
        silenceWindowAfterSeconds: Double = 1.5,
        minSilenceSeconds: Double = 0.18,
        silenceThresholdDecibels: Double = -45.0
    ) {
        self.outputDirectory = outputDirectory
        self.logDirectory = logDirectory
        self.segmentDurationSeconds = segmentDurationSeconds
        self.silenceCutEnabled = silenceCutEnabled
        self.silenceCutConfig = SilenceCutConfig(
            windowBeforeSeconds: max(0.0, silenceWindowBeforeSeconds),
            windowAfterSeconds: max(0.0, silenceWindowAfterSeconds),
            minSilenceSeconds: max(0.0, minSilenceSeconds),
            silenceThresholdDecibels: silenceThresholdDecibels
        )
    }


    func start() async throws -> AsyncThrowingStream<URL, Error> {
        let granted = await requestMicrophonePermission()
        guard granted else { throw RecorderError.microphonePermissionDenied }

        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let inputNode = engine.inputNode
        let inputFormat = inputNode.inputFormat(forBus: 0)
        if inputFormat.channelCount == 0 {
            throw RecorderError.missingInputNode
        }

        let outputSampleRate: Double = 16_000
        guard let outputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: outputSampleRate, channels: 1, interleaved: false) else {
            throw NSError(domain: "AudioSegmentRecorder", code: 1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Couldn’t create the output audio format")])
        }

        // 多通道设备（USB 声卡等）先走手动混缩，converter 只做单声道降采样
        // 规避 macOS 26 上 AVAudioConverter 多通道 downmix 静默输出全零的缺陷
        // （实测 4 声道 USB 声卡会触发，且不返回错误）
        let converterSourceFormat: AVAudioFormat
        if inputFormat.channelCount > 1 {
            guard let monoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inputFormat.sampleRate, channels: 1, interleaved: false) else {
                throw NSError(domain: "AudioSegmentRecorder", code: 6, userInfo: [NSLocalizedDescriptionKey: String(localized: "Couldn’t create the intermediate mono format")])
            }
            converterSourceFormat = monoFormat
        } else {
            converterSourceFormat = inputFormat
        }

        guard let converter = AVAudioConverter(from: converterSourceFormat, to: outputFormat) else {
            throw NSError(domain: "AudioSegmentRecorder", code: 2, userInfo: [NSLocalizedDescriptionKey: String(localized: "Couldn’t create the audio converter")])
        }

        let segmentHardFrameLimit = AVAudioFramePosition(outputSampleRate * maxSegmentDurationSeconds)
        let segmentFrameLimit = min(AVAudioFramePosition(outputSampleRate * segmentDurationSeconds), segmentHardFrameLimit)

        let (stream, continuation) = AsyncThrowingStream<URL, Error>.makeStream()
        // 使用无界缓冲策略，确保 yield 永远不阻塞音频线程
        // 这是解决音频过载警告的关键
        let (audioStream, audioBufferContinuation) = AsyncThrowingStream<AVAudioPCMBuffer, Error>.makeStream(bufferingPolicy: .unbounded)

        stateLock.withLock {
            self.continuation = continuation
            self.audioBufferContinuation = audioBufferContinuation
            self.unsafeAudioBufferContinuation = audioBufferContinuation
            self.bufferFormat = inputFormat
            self.isProcessingDrained = false
        }

        let writer = AudioWriterActor(
            outputDirectory: outputDirectory,
            segmentFrameLimit: segmentFrameLimit,
            segmentHardFrameLimit: segmentHardFrameLimit,
            outputSampleRate: outputSampleRate,
            silenceCutEnabled: silenceCutEnabled,
            silenceCutConfig: silenceCutConfig,
            continuation: continuation,
            log: { self.recorderLog($0) }
        )
        self.writer = writer

        do {
            try await writer.startNewSegment()
        } catch {
            // 首段文件建不出来（磁盘满等）：撤回上面登记的流与 writer，避免残留状态
            recorderLog("startNewSegment failed: \(error.localizedDescription)")
            audioBufferContinuation.finish(throwing: error)
            continuation.finish(throwing: error)
            stateLock.withLock {
                self.continuation = nil
                self.audioBufferContinuation = nil
                self.unsafeAudioBufferContinuation = nil
                self.bufferFormat = nil
                self.isProcessingDrained = true
            }
            self.writer = nil
            throw error
        }

        // 后台处理任务
        // 强捕获 self：Task 生命周期与录音会话一致（stop 后 stream finish 自然退出）。
        // 之前 [weak self] + guard 存在静默死亡路径——self 提前释放时 Task 直接
        // return，tap 继续向无人消费的 stream 塞数据，表现为录音无声断流。
        Task {
            recorderLog("processing task started (channelCount=\(inputFormat.channelCount), inputSampleRate=\(Int(inputFormat.sampleRate)), segment=\(Int(segmentDurationSeconds))s)")
            await self.processAudioStream(audioStream, writer: writer, converter: converter, outputFormat: outputFormat)
            recorderLog("processing task exited")
        }

        startWatchdog(writer: writer)

        // 在音频队列上启动引擎
        return try await withCheckedThrowingContinuation { startContinuation in
            audioQueue.async { [self] in
                do {
                    engine.prepare()
                    try engine.start()

                    let inputNode = engine.inputNode
                    inputNode.removeTap(onBus: 0)

                    // 音频线程回调 - 超轻量级版本
                    // 关键：完全消除 GCD 派发开销，在实时线程上直接复制和 yield
                    // 使用较大的缓冲区大小（8192），减少回调频率，降低过载风险
                    // macOS 27 起 installTap 弃用，改用 installAudioTap：回调为 @Sendable，
                    // 交付只读的 AVReadOnlyAudioPCMBuffer（不可直接 yield，仍需复制）
                    try inputNode.installAudioTap(onBus: 0, bufferSize: 8192, format: inputFormat) { [weak self] buffer, _ in
                        guard let self else { return }

                        // 1. 快速检查：停止标志（无锁，允许竞态）
                        if self.isStopping { return }

                        // 2. 快速检查：引擎是否运行（修复 -10877 错误）
                        if !self.engine.isRunning { return }

                        // 3. 无锁快速路径：直接使用 unsafeAudioBufferContinuation
                        guard let cont = self.unsafeAudioBufferContinuation else { return }

                        // 4. 快速复制缓冲区（在实时线程上执行）
                        // memcpy 是极快的操作（约 20KB），不会导致过载
                        // 相比 GCD 派发开销，直接复制反而更快
                        guard let copy = self.copyBuffer(buffer) else { return }

                        // 5. 直接 yield（无锁）
                        self.tapBufferCount &+= 1
                        cont.yield(copy)
                    }

                    stateLock.withLock {
                        isRunning = true
                    }

                    // 输入/输出设备变化（蓝牙耳机连接断开、拔 USB 声卡等）时 engine 会自行停止且 tap 不再回调，
                    // watchdog 只看积压，察觉不到；收到通知即停止录音并上报，保留已录音频
                    let observer = NotificationCenter.default.addObserver(
                        forName: .AVAudioEngineConfigurationChange,
                        object: engine,
                        queue: nil
                    ) { [weak self] _ in
                        guard let self else { return }
                        self.recorderLog("engine configuration changed, stopping")
                        let error = NSError(
                            domain: "AudioSegmentRecorder",
                            code: 8,
                            userInfo: [NSLocalizedDescriptionKey: String(localized: "The audio device changed (for example, headphones were connected or disconnected), so recording stopped. Start again.")]
                        )
                        Task { await self.stop(reportingError: error) }
                    }
                    stateLock.withLock {
                        configChangeObserver = observer
                    }

                    let startupCheckWriter = writer
                    Task.detached(priority: .userInitiated) { [weak self] in
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        guard let self else { return }
                        if self.tapBufferCount == 0 {
                            let error = NSError(
                                domain: "AudioSegmentRecorder",
                                code: 7,
                                userInfo: [NSLocalizedDescriptionKey: String(localized: "No microphone input detected. Check the input device in System Settings → Sound → Output & Input → Input, and this app’s permission in \(PrivacyPane.microphone.settingsPath).")]
                            )
                            await startupCheckWriter.finish(throwing: error)
                            await self.stop()
                        }
                    }

                    startContinuation.resume(returning: stream)
                } catch {
                    // engine 启动失败：完整回收启动途中已创建的资源。
                    // 只 finish URL 流的话 audioBuffer 流永远无人结束，处理 Task
                    // 永久挂起并强持有 recorder/engine/writer/watchdog（每次泄漏一套）
                    recorderLog("engine start failed: \(error.localizedDescription)")
                    // installAudioTap 可能在 engine.start() 成功后才抛错：engine 须停掉，否则麦克风一直占用
                    engine.inputNode.removeTap(onBus: 0)
                    engine.stop()
                    audioBufferContinuation.finish(throwing: error)
                    stateLock.withLock {
                        unsafeAudioBufferContinuation = nil
                        self.audioBufferContinuation = nil
                        bufferFormat = nil
                    }
                    watchdogTask?.cancel()
                    watchdogTask = nil
                    let writerToFinish = self.writer
                    self.writer = nil
                    Task {
                        // 丢弃启动段（空段会被删除）并结束 writer 持有的 URL 流
                        _ = await writerToFinish?.finalizeCurrent()
                        await writerToFinish?.finish(throwing: error)
                    }
                    continuation.finish(throwing: error)
                    startContinuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Recorder Log & Watchdog

    /// 落盘日志（logDirectory/recorder.log）：录音断流类问题无报错、
    /// Swift 挂起任务对线程采样不可见，文件日志是唯一可靠证据链。
    nonisolated func recorderLog(_ message: String) {
        recorderLogLock.withLock {
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm:ss.SSS"
            let line = "\(formatter.string(from: Date())) \(message)\n"
            guard let data = line.data(using: .utf8) else { return }
            if logHandle == nil {
                let url = logDirectory.appendingPathComponent("recorder.log")
                // 每次会话首次写入时检查大小：超限则轮换为 recorder.log.1（只留一份旧日志），防止无限增长
                if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int,
                   size > Self.recorderLogMaxBytes {
                    let rotated = logDirectory.appendingPathComponent("recorder.log.1")
                    try? FileManager.default.removeItem(at: rotated)
                    try? FileManager.default.moveItem(at: url, to: rotated)
                }
                if !FileManager.default.fileExists(atPath: url.path) {
                    FileManager.default.createFile(atPath: url.path, contents: nil)
                }
                logHandle = try? FileHandle(forWritingTo: url)
                logHandle?.seekToEndOfFile()
            }
            try? logHandle?.write(contentsOf: data)
        }
    }

    /// 处理链路停滞检测：tap 在正常产出而消费侧计数不涨（积压 >100 个缓冲区
    /// 连续 3 个周期），说明处理 Task 静默死亡或深度挂起——此时录音表现为
    /// 「还在录但不吐字」。上报错误让用户可见，并留下日志证据。
    private func startWatchdog(writer: AudioWriterActor) {
        watchdogTask = Task { [weak self] in
            var overThresholdStreak = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self else { break }
                let tap = self.tapBufferCount
                let processed = self.processingCounterLock.withLock { self.processedBufferCount }
                let lag = tap >= processed ? tap - processed : 0
                if lag > 100 {
                    overThresholdStreak += 1
                    self.recorderLog("watchdog: processing lag tap=\(tap) processed=\(processed) lag=\(lag) streak=\(overThresholdStreak)")
                    if overThresholdStreak >= 3 {
                        let error = NSError(
                            domain: "AudioSegmentRecorder",
                            code: 8,
                            userInfo: [NSLocalizedDescriptionKey: String(localized: "Audio processing stalled (buffers waiting: \(lag)), so dictation stopped. Start again.")]
                        )
                        self.recorderLog("watchdog: firing writer.finish(throwing)")
                        await writer.finish(throwing: error)
                        await self.stop()
                        break
                    }
                } else {
                    overThresholdStreak = 0
                }
            }
        }
    }

    nonisolated private func processAudioStream(
        _ stream: AsyncThrowingStream<AVAudioPCMBuffer, Error>,
        writer: AudioWriterActor,
        converter: AVAudioConverter,
        outputFormat: AVAudioFormat
    ) async {
        do {
            for try await buffer in stream {
                await processAudioBuffer(buffer, writer: writer, converter: converter, outputFormat: outputFormat)
            }
            stateLock.withLock { isProcessingDrained = true }
        } catch {
            // 先置位再 stop：stop 会等待排空，否则在这里自等到超时
            stateLock.withLock { isProcessingDrained = true }
            recorderLog("processAudioStream: stream threw: \(error.localizedDescription)")
            await writer.finish(throwing: error)
            await stop()
        }
    }

    nonisolated private func processAudioBuffer(
        _ buffer: AVAudioPCMBuffer,
        writer: AudioWriterActor,
        converter: AVAudioConverter,
        outputFormat: AVAudioFormat
    ) async {
        processingCounterLock.withLock {
            processedBufferCount &+= 1
            if processedBufferCount % 200 == 0 {
                recorderLog("heartbeat: tap=\(tapBufferCount) processed=\(processedBufferCount)")
            }
        }

        // 多通道设备：先在后台线程手动混缩为单声道（相加保留电平，clamp 防削波）
        // 实时回调线程只做复制，混缩不占用音频线程预算
        let sourceBuffer: AVAudioPCMBuffer
        if buffer.format.channelCount > 1 {
            guard let mono = Self.downmixToMono(buffer) else {
                recorderLog("downmix returned nil (frameLength=\(buffer.frameLength))")
                return
            }
            sourceBuffer = mono
        } else {
            sourceBuffer = buffer
        }

        let outputBuffer: AVAudioPCMBuffer
        do {
            outputBuffer = try convertToOutputFormat(sourceBuffer, converter: converter, outputFormat: outputFormat)
        } catch {
            recorderLog("convert failed: \(error.localizedDescription)")
            await writer.finish(throwing: error)
            await stop()
            return
        }

        let outputFrameCount = outputBuffer.frameLength
        guard outputFrameCount > 0 else { return }

        do {
            var startFrame: AVAudioFrameCount = 0
            while startFrame < outputFrameCount {
                let remainingFrames = await writer.getRemainingFrames()
                let available = AVAudioFrameCount(min(remainingFrames, Int64(outputFrameCount - startFrame)))
                
                guard available > 0 else {
                    try await Task.sleep(nanoseconds: 1_000_000)
                    continue
                }

                guard let chunk = sliceBuffer(outputBuffer, startFrame: startFrame, frameCount: available) else {
                    break
                }

                let peakDecibels = AudioPeakDetector.bufferPeakDecibels(chunk) ?? -180
                let isSilent = peakDecibels < silenceCutConfig.silenceThresholdDecibels

                if let completedURL = try await writer.writeChunk(chunk, isSilent: isSilent, peakDecibels: peakDecibels) {
                    await writer.yieldSegment(completedURL)
                }

                startFrame += available
            }
        } catch {
            recorderLog("writeChunk/startNewSegment failed: \(error.localizedDescription)")
            await writer.finish(throwing: error)
            await stop()
        }
    }

    /// 多通道 Float32 缓冲区混缩为单声道（各通道相加，非平均——平均会按通道数损失电平）
    nonisolated private static func downmixToMono(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let floatData = buffer.floatChannelData else { return nil }
        let channelCount = Int(buffer.format.channelCount)
        let frameLength = Int(buffer.frameLength)
        guard channelCount > 1, frameLength > 0 else { return nil }
        guard let monoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.format.sampleRate, channels: 1, interleaved: false),
              let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameCapacity),
              let monoData = mono.floatChannelData else { return nil }

        for frame in 0..<frameLength {
            var sum: Float = 0
            for channel in 0..<channelCount {
                sum += floatData[channel][frame]
            }
            monoData[0][frame] = max(-1.0, min(sum, 1.0))
        }
        mono.frameLength = buffer.frameLength
        return mono
    }

    nonisolated private func convertToOutputFormat(
        _ inputBuffer: AVAudioPCMBuffer,
        converter: AVAudioConverter,
        outputFormat: AVAudioFormat
    ) throws -> AVAudioPCMBuffer {
        final class ConverterInputState: @unchecked Sendable {
            private let lock = NSLock()
            private var nextFrame: AVAudioFrameCount = 0
            private let inputBuffer: AVAudioPCMBuffer

            init(inputBuffer: AVAudioPCMBuffer) {
                self.inputBuffer = inputBuffer
            }

            func nextSlice(requestedFrames: AVAudioFrameCount) -> AVAudioPCMBuffer? {
                lock.withLock {
                    let total = inputBuffer.frameLength
                    guard nextFrame < total else { return nil }
                    let available = total - nextFrame
                    let count = min(requestedFrames, available)
                    guard count > 0 else { return nil }

                    guard let out = AVAudioPCMBuffer(pcmFormat: inputBuffer.format, frameCapacity: count) else { return nil }
                    out.frameLength = count

                    let bytesPerFrame = Int(inputBuffer.format.streamDescription.pointee.mBytesPerFrame)
                    guard bytesPerFrame > 0 else { return nil }

                    let srcPointer = UnsafeMutablePointer<AudioBufferList>(mutating: inputBuffer.audioBufferList)
                    let dstPointer = UnsafeMutablePointer<AudioBufferList>(mutating: out.audioBufferList)
                    let srcList = UnsafeMutableAudioBufferListPointer(srcPointer)
                    let dstList = UnsafeMutableAudioBufferListPointer(dstPointer)

                    guard srcList.count == dstList.count else { return nil }

                    let byteOffset = Int(nextFrame) * bytesPerFrame
                    let byteCount = Int(count) * bytesPerFrame

                    for index in 0..<srcList.count {
                        guard let srcBase = srcList[index].mData, let dstBase = dstList[index].mData else { return nil }
                        memcpy(dstBase, srcBase.advanced(by: byteOffset), byteCount)
                        dstList[index].mDataByteSize = UInt32(byteCount)
                    }

                    nextFrame += count
                    return out
                }
            }
        }

        let inputFrameCount = inputBuffer.frameLength
        guard inputFrameCount > 0 else {
            guard let empty = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: 1) else {
                throw NSError(domain: "AudioSegmentRecorder", code: 3, userInfo: [NSLocalizedDescriptionKey: String(localized: "Couldn’t create the output buffer")])
            }
            empty.frameLength = 0
            return empty
        }

        let ratio = outputFormat.sampleRate / inputBuffer.format.sampleRate
        let estimated = Int(ceil(Double(inputFrameCount) * ratio)) + 1
        let capacity = AVAudioFrameCount(max(1, estimated))

        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
            throw NSError(domain: "AudioSegmentRecorder", code: 4, userInfo: [NSLocalizedDescriptionKey: String(localized: "Couldn’t create the output buffer")])
        }

        let inputState = ConverterInputState(inputBuffer: inputBuffer)
        var error: NSError?

        let status = converter.convert(to: outputBuffer, error: &error) { inNumberOfFrames, outStatus -> AVAudioBuffer? in
            let requested = max(1, AVAudioFrameCount(inNumberOfFrames))
            if let slice = inputState.nextSlice(requestedFrames: requested) {
                outStatus.pointee = .haveData
                return slice
            }

            outStatus.pointee = .noDataNow
            return nil
        }

        if status == .error {
            throw error ?? NSError(domain: "AudioSegmentRecorder", code: 5, userInfo: [NSLocalizedDescriptionKey: String(localized: "Audio format conversion failed")])
        }

        return outputBuffer
    }

    nonisolated func stop() async {
        await stop(reportingError: nil)
    }

    /// reportingError 非空时，在交付最后一段后以该错误结束段流（消费侧据此标记会话失败）
    nonisolated func stop(reportingError: Error?) async {
        let observerToRemove = stateLock.withLock {
            let o = configChangeObserver
            configChangeObserver = nil
            return o
        }
        if let observerToRemove {
            NotificationCenter.default.removeObserver(observerToRemove)
        }

        let wasRunning = stateLock.withLock {
            let running = isRunning
            isStopping = true
            isRunning = false
            return running
        }

        guard wasRunning else {
            stateLock.withLock { isStopping = false }
            return
        }

        // 清理 unsafe 副本，防止音频线程继续 yield
        stateLock.withLock {
            unsafeAudioBufferContinuation = nil
            audioBufferContinuation?.finish()
            audioBufferContinuation = nil
            bufferFormat = nil
        }

        await withCheckedContinuation { (stopContinuation: CheckedContinuation<Void, Never>) in
            audioQueue.async { [self] in
                engine.inputNode.removeTap(onBus: 0)
                engine.stop()
                stopContinuation.resume()
            }
        }

        // 音频流已 finish，但处理 Task 可能还在消费积压的缓冲（CPU 繁忙时）；
        // 先等它写完再 finalize，否则 writer 关闭文件后尾音被静默丢弃
        let clock = ContinuousClock()
        let drainDeadline = clock.now.advanced(by: Self.drainTimeout)
        while !stateLock.withLock({ isProcessingDrained }), clock.now < drainDeadline {
            try? await Task.sleep(for: Self.drainPollInterval)
        }

        // Finalize 当前 segment 并 yield
        if let writer = self.writer {
            if let finalURL = await writer.finalizeCurrent() {
                await writer.yieldSegment(finalURL)
            }
            if let reportingError {
                await writer.finish(throwing: reportingError)
            } else {
                await writer.finish()
            }
        }
        self.writer = nil

        let capturedContinuation = stateLock.withLock {
            let c = continuation
            continuation = nil
            return c
        }

        capturedContinuation?.finish()

        stateLock.withLock {
            isStopping = false
        }

        watchdogTask?.cancel()
        watchdogTask = nil
        recorderLog("recorder stopped (tap=\(tapBufferCount) processed=\(processingCounterLock.withLock { processedBufferCount }))")
        recorderLogLock.withLock {
            try? logHandle?.close()
            logHandle = nil
        }
    }


    // MARK: - Buffer Operations

    /// 复制缓冲区（在 bufferQueue 上调用）
    nonisolated private func copyBuffer(_ source: AVReadOnlyAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let frameLength = AVAudioFrameCount(source.frameLength)
        guard let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: frameLength) else {
            return nil
        }
        copy.frameLength = frameLength

        let bytesPerFrame = Int(source.format.streamDescription.pointee.mBytesPerFrame)
        guard bytesPerFrame > 0 else { return nil }

        let dstList = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        let byteCount = source.frameLength * bytesPerFrame

        // 只读访问源数据（不得经 mData 写入源缓冲）
        source.withUnsafeAudioBufferList { srcPointer in
            let srcList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: srcPointer))
            for index in 0..<min(srcList.count, dstList.count) {
                guard let srcBase = srcList[index].mData, let dstBase = dstList[index].mData else { continue }
                memcpy(dstBase, srcBase, byteCount)
                dstList[index].mDataByteSize = UInt32(byteCount)
            }
        }

        return copy
    }

    nonisolated private func sliceBuffer(_ buffer: AVAudioPCMBuffer, startFrame: AVAudioFrameCount, frameCount: AVAudioFrameCount) -> AVAudioPCMBuffer? {
        guard frameCount > 0 else { return nil }
        guard startFrame + frameCount <= buffer.frameLength else { return nil }

        guard let out = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: frameCount) else { return nil }
        out.frameLength = frameCount

        let bytesPerFrame = Int(buffer.format.streamDescription.pointee.mBytesPerFrame)
        guard bytesPerFrame > 0 else { return nil }

        let srcPointer = UnsafeMutablePointer<AudioBufferList>(mutating: buffer.audioBufferList)
        let dstPointer = UnsafeMutablePointer<AudioBufferList>(mutating: out.audioBufferList)
        let srcList = UnsafeMutableAudioBufferListPointer(srcPointer)
        let dstList = UnsafeMutableAudioBufferListPointer(dstPointer)

        let byteOffset = Int(startFrame) * bytesPerFrame
        let byteCount = Int(frameCount) * bytesPerFrame

        guard srcList.count == dstList.count else { return nil }

        for index in 0..<srcList.count {
            guard let srcBase = srcList[index].mData, let dstBase = dstList[index].mData else { return nil }
            memcpy(dstBase, srcBase.advanced(by: byteOffset), byteCount)
            dstList[index].mDataByteSize = UInt32(byteCount)
        }

        return out
    }

    // MARK: - Silence Detection

    /// 使用峰值检测（比 RMS 更快）
    // MARK: - Permissions

    private func requestMicrophonePermission() async -> Bool {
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
}
