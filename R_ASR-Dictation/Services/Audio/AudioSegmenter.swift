import AVFoundation
import Foundation

// MARK: - Audio Segmenter

/// 长音频预处理与切段器：按服务商策略决定直传、单文件转码或静音切段
///
/// - 符合服务商原生格式、体积与时长上限的文件原样直传，不转码、不写临时文件
/// - 非原生格式但未超直传上限（且转码为 16kHz 单声道 16-bit WAV 后不超体积上限）的文件，流式转码为单个 WAV
/// - 超限文件：按 50ms 粒度扫描峰值电平，在每段的 [min, max] 时长窗口里找最安静的 200ms 下刀，
///   不依赖固定静音阈值（有底噪的录音也能找到相对停顿）；所有段严格 ≤ `maxSegmentDuration`
/// - 分段流式导出为 16kHz 单声道 16-bit PCM WAV（与麦克风录音一致），多声道先取平均再降采样
/// - 每次调用使用独立临时目录，用完调用 `Segmentation.cleanup()` 删除
///
/// 整个过程在后台执行（`@concurrent`），可通过任务取消中断
nonisolated struct AudioSegmenter: Sendable {

    struct Configuration: Sendable {
        /// 单段最长时长（秒）。30 秒是 GLM-ASR-2512 的 API 硬限制（错误码 1214），
        /// StepFun 未公布上限；留 2 秒余量，默认按此切段
        var maxSegmentDuration: TimeInterval = 28.0
        /// 单段最短时长（秒）：下刀点不早于段首 + 此值，避免切出过多碎段
        var minSegmentDuration: TimeInterval = 15.0
        /// 末段最短时长（秒）：剩余部分短于此值时把上一刀前移，不留几秒的尾巴
        var minTailDuration: TimeInterval = 5.0
        /// 电平扫描粒度（秒）
        var analysisChunkDuration: TimeInterval = 0.05
        /// 下刀处需要连续安静的块数（4 × 50ms = 200ms）
        var quietRunChunks: Int = 4
        /// 安静程度的分档宽度（dB）：同一档内优先选离目标时长最近的位置
        var quietnessBinDecibels: Double = 3.0
    }

    /// 切段/转码预处理结果
    struct Segmentation: Sendable {
        /// 依次转写的音频 URL；原样直传时只有原文件一项
        let segmentURLs: [URL]
        /// 本次预处理的临时目录；原样直传时为 nil
        let tempDirectory: URL?

        var isSegmented: Bool { tempDirectory != nil }

        func cleanup() {
            guard let tempDirectory else { return }
            try? FileManager.default.removeItem(at: tempDirectory)
        }
    }

    enum SegmenterError: LocalizedError {
        case bufferAllocationFailed
        case conversionFailed(Error?)
        case unsupportedFormat(String)
        case fileTooLargeToSegment(String, maxBytes: Int64)

        var errorDescription: String? {
            switch self {
            case .bufferAllocationFailed:
                return String(localized: "Couldn’t prepare the audio: no audio buffer could be allocated")
            case .conversionFailed(let error):
                guard let error else { return String(localized: "Couldn’t prepare the audio: format conversion failed") }
                return String(localized: "Couldn’t prepare the audio: format conversion failed (\(error.localizedDescription))")
            case .unsupportedFormat(let ext):
                let label = ext.isEmpty ? String(localized: "unknown format") : ".\(ext)"
                return String(localized: "Unsupported audio format (\(label)). Your current provider doesn’t accept it, and macOS can’t decode it for conversion.")
            case .fileTooLargeToSegment(let ext, let maxBytes):
                let label = ext.isEmpty ? String(localized: "This audio file") : String(localized: "This .\(ext) file")
                let limitLabel = Self.formatByteLimit(maxBytes)
                return String(localized: "\(label) is over the upload limit (\(limitLabel)), and macOS can’t decode it to split it. Convert it to WAV, MP3, or M4A, then try again.")
            }
        }

        private static func formatByteLimit(_ bytes: Int64) -> String {
            if bytes >= 1_000_000_000, bytes % 1_000_000_000 == 0 {
                return "\(bytes / 1_000_000_000) GB"
            }
            if bytes >= 1_000_000 {
                return "\(bytes / 1_000_000) MB"
            }
            return "\(bytes) B"
        }
    }

    /// 流式读写与转换的单块帧数（约 1.36 秒 @ 48kHz，峰值内存保持在数 MB 内）
    private static let streamChunkFrames: AVAudioFrameCount = 65_536

    var configuration = Configuration()

    /// 兼容旧接口：按默认 Z.AI 策略与当前 `configuration` 预处理音频文件
    @concurrent
    func segment(fileURL: URL) async throws -> Segmentation {
        let base = ASRAudioFilePolicy.policy(for: .zai)
        let compatPolicy = ASRAudioFilePolicy(
            provider: base.provider,
            modelDisplayName: base.modelDisplayName,
            nativeExtensions: base.nativeExtensions,
            maxDirectFileSizeBytes: base.maxDirectFileSizeBytes,
            maxDirectDuration: configuration.maxSegmentDuration,
            segmentConfiguration: configuration,
            nativeFormatsLabel: base.nativeFormatsLabel,
            limitsLabel: base.limitsLabel,
            behaviorSummary: base.behaviorSummary
        )
        return try await prepare(fileURL: fileURL, policy: compatPolicy)
    }

    /// 按指定服务商策略预处理音频文件（直传、单文件流式转码或按静音停顿切段）
    @concurrent
    func prepare(fileURL: URL, policy: ASRAudioFilePolicy) async throws -> Segmentation {
        try fileURL.withSecurityScopedAccess { try prepareAccessibleFile(fileURL, policy: policy) }
    }

    private func prepareAccessibleFile(_ fileURL: URL, policy: ASRAudioFilePolicy) throws -> Segmentation {
        let ext = fileURL.pathExtension.lowercased()
        let fileSize = try Self.accessibleFileByteSize(for: fileURL)

        if let audioFile = try? AVAudioFile(forReading: fileURL),
           audioFile.processingFormat.sampleRate > 0,
           audioFile.processingFormat.commonFormat == .pcmFormatFloat32 {
            let sampleRate = audioFile.processingFormat.sampleRate
            let totalFrames = max(0, audioFile.length)
            let duration = Double(totalFrames) / sampleRate

            // 情形 A：原生支持且体积、时长均在直传上限内 -> 原样直传
            if policy.supportsNativeExtension(ext),
               fileSize <= policy.maxDirectFileSizeBytes,
               duration <= policy.maxDirectDuration {
                return Segmentation(segmentURLs: [fileURL], tempDirectory: nil)
            }

            // 情形 B：非原生格式但时长未超限，且转为 16kHz 单声道 16-bit WAV 后不超体积上限 -> 单文件流式转码
            let estimatedWAVBytes = Int64(ceil(duration * 32_000)) + 4_096
            if !policy.supportsNativeExtension(ext),
               duration <= policy.maxDirectDuration,
               estimatedWAVBytes <= policy.maxDirectFileSizeBytes {
                let tempDirectory = try Self.makeTempDirectory()
                do {
                    try Task.checkCancellation()
                    let convertedURL = tempDirectory.appendingPathComponent("converted.wav")
                    try exportSegment(from: audioFile, range: 0..<totalFrames, to: convertedURL)
                    return Segmentation(segmentURLs: [convertedURL], tempDirectory: tempDirectory)
                } catch {
                    try? FileManager.default.removeItem(at: tempDirectory)
                    throw error
                }
            }

            // 情形 C：超限文件按策略切段并流式导出为 16kHz 单声道 16-bit WAV
            let segmentConfig = policy.segmentConfiguration
            let maxFrames = max(1, AVAudioFramePosition(segmentConfig.maxSegmentDuration * sampleRate))
            let plans: [Range<AVAudioFramePosition>]
            if totalFrames <= maxFrames {
                // 时长未超单段上限（通常是高码率/多声道导致原文件超体积上限），整段流式导出为单个 WAV
                plans = [0..<totalFrames]
            } else {
                let chunkFrames = max(1, AVAudioFramePosition(sampleRate * segmentConfig.analysisChunkDuration))
                let (levels, readFrames) = try chunkPeakLevels(audioFile: audioFile, chunkFrames: chunkFrames)
                let effectiveTotalFrames = (readFrames > 0 && readFrames < totalFrames) ? readFrames : totalFrames
                plans = planSegments(
                    totalFrames: effectiveTotalFrames,
                    sampleRate: sampleRate,
                    chunkFrames: chunkFrames,
                    levels: levels,
                    configuration: segmentConfig
                )
            }

            let tempDirectory = try Self.makeTempDirectory()
            do {
                var urls: [URL] = []
                urls.reserveCapacity(plans.count)
                for (index, range) in plans.enumerated() {
                    try Task.checkCancellation()
                    let url = tempDirectory.appendingPathComponent(String(format: "segment-%03d.wav", index + 1))
                    try exportSegment(from: audioFile, range: range, to: url)
                    urls.append(url)
                }
                return Segmentation(segmentURLs: urls, tempDirectory: tempDirectory)
            } catch {
                try? FileManager.default.removeItem(at: tempDirectory)
                throw error
            }
        }

        // AVAudioFile 无法解析（如部分 ogg/opus/webm 容器）
        guard policy.supportsNativeExtension(ext) else {
            throw SegmenterError.unsupportedFormat(ext)
        }
        guard fileSize <= policy.maxDirectFileSizeBytes else {
            throw SegmenterError.fileTooLargeToSegment(ext, maxBytes: policy.maxDirectFileSizeBytes)
        }
        return Segmentation(segmentURLs: [fileURL], tempDirectory: nil)
    }

    private static func makeTempDirectory() throws -> URL {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AudioSegmenter", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        return tempDirectory
    }

    private static func accessibleFileByteSize(for fileURL: URL) throws -> Int64 {
        let values = try fileURL.resourceValues(forKeys: [.fileSizeKey])
        if let size = values.fileSize {
            return Int64(size)
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        if let size = (attributes[.size] as? NSNumber)?.int64Value {
            return size
        }
        return 0
    }

    // MARK: - 电平扫描

    /// 每 `chunkFrames` 帧一个峰值电平（dB），并返回实际可读帧数（防止压缩格式估算 length 偏大）
    private func chunkPeakLevels(
        audioFile: AVAudioFile,
        chunkFrames: AVAudioFramePosition
    ) throws -> (levels: [Double], readFrames: AVAudioFramePosition) {
        let format = audioFile.processingFormat
        // 一次读多个块减少 I/O 调用，再按块切片统计
        let chunksPerRead: AVAudioFramePosition = 64
        let readCapacity = AVAudioFrameCount(max(1, min(chunkFrames * chunksPerRead, AVAudioFramePosition(UInt32.max))))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: readCapacity),
              let channelData = buffer.floatChannelData
        else { throw SegmenterError.bufferAllocationFailed }

        let channelCount = Int(format.channelCount)
        var levels: [Double] = []
        levels.reserveCapacity(Int(audioFile.length / chunkFrames) + 1)
        var totalReadFrames: AVAudioFramePosition = 0
        var reachedEOF = false
        audioFile.framePosition = 0

        while audioFile.framePosition < audioFile.length {
            try Task.checkCancellation()
            buffer.frameLength = 0
            let remainingFrames = max(0, audioFile.length - audioFile.framePosition)
            let frameCount = AVAudioFrameCount(max(1, min(AVAudioFramePosition(readCapacity), remainingFrames)))
            do {
                try audioFile.read(into: buffer, frameCount: frameCount)
            } catch {
                let nsError = error as NSError
                guard nsError.domain == NSOSStatusErrorDomain,
                      nsError.code == Int(kAudioFileEndOfFileError) else {
                    throw error
                }
                reachedEOF = true
                if buffer.frameLength == 0 { break }
            }
            let frameLength = Int(buffer.frameLength)
            guard frameLength > 0 else { break }
            totalReadFrames += AVAudioFramePosition(frameLength)

            var chunkStart = 0
            while chunkStart < frameLength {
                let chunkEnd = min(chunkStart + Int(chunkFrames), frameLength)
                var peak: Float = 0
                for channel in 0..<channelCount {
                    let samples = channelData[channel]
                    for frame in chunkStart..<chunkEnd {
                        peak = max(peak, abs(samples[frame]))
                    }
                }
                levels.append(20.0 * log10(max(Double(peak), 1e-9)))
                chunkStart = chunkEnd
            }
            if reachedEOF { break }
        }
        return (levels, totalReadFrames)
    }

    // MARK: - 分段规划

    /// 生成分段帧范围；保证每段 ≤ maxSegmentDuration，且首尾相接覆盖整个文件
    private func planSegments(
        totalFrames: AVAudioFramePosition,
        sampleRate: Double,
        chunkFrames: AVAudioFramePosition,
        levels: [Double],
        configuration: Configuration
    ) -> [Range<AVAudioFramePosition>] {
        let maxFrames = max(1, AVAudioFramePosition(configuration.maxSegmentDuration * sampleRate))
        guard totalFrames > maxFrames else {
            return [0..<totalFrames]
        }

        let minFrames = min(max(1, AVAudioFramePosition(configuration.minSegmentDuration * sampleRate)), maxFrames)
        let tailFrames = min(max(0, AVAudioFramePosition(configuration.minTailDuration * sampleRate)), maxFrames - 1)
        let targetFrames = (minFrames + maxFrames) / 2

        var plans: [Range<AVAudioFramePosition>] = []
        var start: AVAudioFramePosition = 0

        while totalFrames - start > maxFrames {
            var cut = quietestCut(
                windowStart: start + minFrames,
                windowEnd: start + maxFrames,
                target: start + targetFrames,
                chunkFrames: chunkFrames,
                levels: levels,
                configuration: configuration
            )
            // 剩余不足末段最短时长：前移下刀点。此时剩余 < maxFrames + tailFrames，
            // 前移后本段仍 > maxFrames - tailFrames > 0，且不超过 maxFrames
            if totalFrames - cut < tailFrames {
                cut = totalFrames - tailFrames
            }
            // 边界保护：确保每次切分严格推进且不超过 maxFrames、不产生空尾段
            let upperBound = min(start + maxFrames, totalFrames - 1)
            let lowerBound = min(start + 1, upperBound)
            cut = min(max(cut, lowerBound), upperBound)

            plans.append(start..<cut)
            start = cut
        }
        if start < totalFrames {
            plans.append(start..<totalFrames)
        }
        return plans
    }

    /// 在 [windowStart, windowEnd] 内找连续 `quietRunChunks` 块最大峰值最低的位置，返回其中点帧
    private func quietestCut(
        windowStart: AVAudioFramePosition,
        windowEnd: AVAudioFramePosition,
        target: AVAudioFramePosition,
        chunkFrames: AVAudioFramePosition,
        levels: [Double],
        configuration: Configuration
    ) -> AVAudioFramePosition {
        let run = max(1, configuration.quietRunChunks)
        guard !levels.isEmpty, levels.count >= run else { return windowEnd }

        let firstChunk = max(0, Int((windowStart + chunkFrames - 1) / chunkFrames))
        let lastChunk = min(Int(windowEnd / chunkFrames) - run, levels.count - run)
        guard firstChunk <= lastChunk else { return windowEnd }

        let binWidth = max(configuration.quietnessBinDecibels, 0.1)
        var best: (bin: Int, distance: AVAudioFramePosition, cut: AVAudioFramePosition)?
        for index in firstChunk...lastChunk {
            let loudest = levels[index..<(index + run)].max() ?? 0
            let bin = Int((loudest / binWidth).rounded(.down))
            let cut = (AVAudioFramePosition(index) * chunkFrames) + (AVAudioFramePosition(run) * chunkFrames) / 2
            let distance = abs(cut - target)
            if let current = best, (current.bin, current.distance) <= (bin, distance) { continue }
            best = (bin, distance, cut)
        }
        guard let best else { return windowEnd }
        return min(max(best.cut, windowStart), windowEnd)
    }

    // MARK: - 流式导出

    /// 把一段帧范围流式导出为 16kHz 单声道 16-bit PCM WAV（固定分块读写，适配 8GB 内存设备处理超长音频）
    private func exportSegment(from audioFile: AVAudioFile, range: Range<AVAudioFramePosition>, to url: URL) throws {
        let sourceFormat = audioFile.processingFormat
        guard let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        ) else {
            throw SegmenterError.conversionFailed(nil)
        }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: outputFormat.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: true,
        ]
        let outputFile = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatInt16, interleaved: false)
        guard !range.isEmpty else { return }

        let readChunkFrames = Self.streamChunkFrames
        let outputChunkFrames = Self.streamChunkFrames

        guard let sourceBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: readChunkFrames),
              let outputBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: outputChunkFrames)
        else {
            throw SegmenterError.bufferAllocationFailed
        }

        // 多声道手动平均混缩为单声道，不交给 AVAudioConverter 做 downmix
        // （声道布局非标准时它会静默输出全零，不报错）
        let monoFormat: AVAudioFormat
        let monoBuffer: AVAudioPCMBuffer?
        if sourceFormat.channelCount > 1 {
            guard let createdFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: sourceFormat.sampleRate,
                channels: 1,
                interleaved: false
            ),
            let createdBuffer = AVAudioPCMBuffer(pcmFormat: createdFormat, frameCapacity: readChunkFrames)
            else {
                throw SegmenterError.bufferAllocationFailed
            }
            monoFormat = createdFormat
            monoBuffer = createdBuffer
        } else {
            monoFormat = sourceFormat
            monoBuffer = nil
        }

        guard let converter = AVAudioConverter(from: monoFormat, to: outputFormat) else {
            throw SegmenterError.conversionFailed(nil)
        }

        audioFile.framePosition = range.lowerBound
        var remainingFrames: AVAudioFramePosition = range.upperBound - range.lowerBound
        var reachedEOF = false
        var readError: Error?

        while true {
            try Task.checkCancellation()
            outputBuffer.frameLength = 0
            var conversionError: NSError?

            let status = converter.convert(to: outputBuffer, error: &conversionError) { requestedPackets, outStatus -> AVAudioBuffer? in
                if reachedEOF || remainingFrames <= 0 {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                if Task.isCancelled {
                    readError = CancellationError()
                    outStatus.pointee = .endOfStream
                    return nil
                }

                var framesToRead = min(remainingFrames, AVAudioFramePosition(readChunkFrames))
                if requestedPackets > 0 {
                    framesToRead = min(framesToRead, AVAudioFramePosition(requestedPackets))
                }
                let count = AVAudioFrameCount(max(1, framesToRead))

                sourceBuffer.frameLength = 0
                do {
                    try audioFile.read(into: sourceBuffer, frameCount: count)
                } catch {
                    let nsError = error as NSError
                    guard nsError.domain == NSOSStatusErrorDomain,
                          nsError.code == Int(kAudioFileEndOfFileError) else {
                        readError = error
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    reachedEOF = true
                    if sourceBuffer.frameLength == 0 {
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                }

                guard sourceBuffer.frameLength > 0 else {
                    reachedEOF = true
                    outStatus.pointee = .endOfStream
                    return nil
                }

                remainingFrames -= AVAudioFramePosition(sourceBuffer.frameLength)
                if let monoBuffer {
                    do {
                        try Self.fillMonoBuffer(from: sourceBuffer, into: monoBuffer)
                    } catch {
                        readError = error
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    outStatus.pointee = .haveData
                    return monoBuffer
                } else {
                    outStatus.pointee = .haveData
                    return sourceBuffer
                }
            }

            if let readError {
                throw readError
            }
            if status == .error {
                throw SegmenterError.conversionFailed(conversionError)
            }
            if outputBuffer.frameLength > 0 {
                try outputFile.write(from: outputBuffer)
            }
            if status == .endOfStream {
                break
            }
            if (status == .inputRanDry || outputBuffer.frameLength == 0) && (reachedEOF || remainingFrames <= 0) {
                break
            }
        }
    }

    /// 多声道原地取平均混成单声道（文件转写没有静音过滤，平均可避免相加削波；
    /// 不交给 AVAudioConverter 做 downmix，声道布局非标准时它会静默输出全零）
    private static func fillMonoBuffer(from source: AVAudioPCMBuffer, into mono: AVAudioPCMBuffer) throws {
        let channelCount = Int(source.format.channelCount)
        let frameLength = Int(source.frameLength)
        guard channelCount > 1,
              frameLength <= Int(mono.frameCapacity),
              let input = source.floatChannelData,
              let output = mono.floatChannelData?[0]
        else {
            throw SegmenterError.bufferAllocationFailed
        }

        let scale = 1.0 / Float(channelCount)
        for frame in 0..<frameLength {
            var sum: Float = 0
            for channel in 0..<channelCount {
                sum += input[channel][frame]
            }
            output[frame] = sum * scale
        }
        mono.frameLength = source.frameLength
    }
}
