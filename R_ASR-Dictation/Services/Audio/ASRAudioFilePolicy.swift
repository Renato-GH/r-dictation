import Foundation

// MARK: - ASR Audio File Policy

/// 各 ASR 服务商音频文件转写规格的唯一事实来源。
///
/// 规格依据各家官方文档并留有客户端安全余量，供文件导入、转码/切段预处理及界面说明统一引用。
///
/// - Z.AI: https://docs.z.ai/guides/audio/glm-asr-2512
/// - StepFun: https://platform.stepfun.ai/docs/en/api-reference/audio/asr-sse
/// - Microsoft: https://learn.microsoft.com/en-us/azure/ai-services/speech-service/mai-transcribe
/// - OpenAI: https://developers.openai.com/api/docs/guides/speech-to-text
/// - Google: https://aistudio.google.com/docs/models/gemini-transcribe-1
nonisolated struct ASRAudioFilePolicy: Sendable {
    let provider: APIProvider
    let modelDisplayName: String
    /// 服务端原生支持的扩展名（小写，不含前导点）
    let nativeExtensions: [String]
    /// 留余量的客户端直传文件体积上限（字节）
    let maxDirectFileSizeBytes: Int64
    /// 单次直传时长上限（秒）
    let maxDirectDuration: TimeInterval
    /// 超出直传上限时的本地切段配置
    let segmentConfiguration: AudioSegmenter.Configuration

    // MARK: - UI 展示摘要（简明中文）

    let nativeFormatsLabel: String
    let limitsLabel: String
    let behaviorSummary: String

    // MARK: - 支持的全部输入扩展名

    /// 应用允许用户选择或拖入的音频文件扩展名（小写）
    static let supportedInputExtensions: [String] = [
        "m4a", "mp3", "wav", "aac", "flac", "ogg", "opus",
        "aiff", "aif", "caf", "mp4", "mpeg", "mpga", "webm",
    ]

    // MARK: - 五家 ASR 服务商策略定义

    private static let zaiPolicy = ASRAudioFilePolicy(
        provider: .zai,
        modelDisplayName: "glm-asr-2512",
        nativeExtensions: ["wav", "mp3"],
        maxDirectFileSizeBytes: 24_000_000,
        maxDirectDuration: 28.0,
        segmentConfiguration: AudioSegmenter.Configuration(
            maxSegmentDuration: 28.0,
            minSegmentDuration: 15.0,
            minTailDuration: 5.0
        ),
        nativeFormatsLabel: String(localized: "WAV, MP3"),
        limitsLabel: String(localized: "≤ 28 seconds and ≤ 24 MB per segment"),
        behaviorSummary: String(localized: "WAV and MP3 are uploaded as they are; other formats are converted to WAV. Audio over 28 seconds or 24 MB is split at pauses (up to 28 seconds each).")
    )

    private static let stepFunPolicy = ASRAudioFilePolicy(
        provider: .stepFun,
        modelDisplayName: "stepaudio-2.5-asr",
        nativeExtensions: ["wav", "mp3", "ogg"],
        maxDirectFileSizeBytes: 15_000_000,
        maxDirectDuration: 28.0,
        segmentConfiguration: AudioSegmenter.Configuration(
            maxSegmentDuration: 28.0,
            minSegmentDuration: 15.0,
            minTailDuration: 5.0
        ),
        nativeFormatsLabel: String(localized: "WAV, MP3, OGG"),
        limitsLabel: String(localized: "≤ 28 seconds and ≤ 15 MB per segment"),
        behaviorSummary: String(localized: "WAV, MP3, and OGG are uploaded as they are; other formats are converted to WAV. Audio over 28 seconds or 15 MB is split at pauses (up to 28 seconds each).")
    )

    private static let microsoftPolicy = ASRAudioFilePolicy(
        provider: .microsoft,
        modelDisplayName: "MAI-Transcribe-2.5",
        nativeExtensions: ["wav", "mp3", "flac", "ogg"],
        maxDirectFileSizeBytes: 240_000_000,
        maxDirectDuration: 7_080.0,
        segmentConfiguration: AudioSegmenter.Configuration(
            maxSegmentDuration: 1_800.0,
            minSegmentDuration: 1_500.0,
            minTailDuration: 120.0
        ),
        nativeFormatsLabel: String(localized: "WAV, MP3, FLAC, OGG"),
        limitsLabel: String(localized: "Provider: < 2 hours / 250 MB. This app: ≤ 118 minutes / 240 MB per upload"),
        behaviorSummary: String(localized: "WAV, MP3, FLAC, and OGG (Opus) are uploaded as they are (M4A isn’t supported and is converted to WAV). Audio over 118 minutes or 240 MB is split at pauses (up to 30 minutes each).")
    )

    private static let openAIPolicy = ASRAudioFilePolicy(
        provider: .openAI,
        modelDisplayName: "gpt-transcribe",
        nativeExtensions: ["m4a", "mp3", "mp4", "mpeg", "mpga", "wav", "flac", "ogg", "webm"],
        maxDirectFileSizeBytes: 24_000_000,
        maxDirectDuration: 3_600.0,
        segmentConfiguration: AudioSegmenter.Configuration(
            maxSegmentDuration: 600.0,
            minSegmentDuration: 480.0,
            minTailDuration: 60.0
        ),
        nativeFormatsLabel: String(localized: "M4A, MP3, MP4, MPEG, MPGA, WAV, FLAC, OGG, WebM"),
        limitsLabel: String(localized: "≤ 24 MB per upload (provider limit: 25 MB). This app: ≤ 60 minutes"),
        behaviorSummary: String(localized: "M4A, MP3, MP4, MPEG, MPGA, WAV, FLAC, OGG, and WebM are uploaded as they are; other formats are converted to WAV. Audio over 24 MB or 60 minutes is split at pauses (up to 10 minutes each).")
    )

    private static let googlePolicy = ASRAudioFilePolicy(
        provider: .google,
        modelDisplayName: "gemini-transcribe-1",
        nativeExtensions: ["m4a", "mp3", "mpeg", "wav", "aac", "flac", "ogg", "opus", "aiff", "aif", "webm"],
        maxDirectFileSizeBytes: 2_000_000_000,
        maxDirectDuration: 3_600.0,
        segmentConfiguration: AudioSegmenter.Configuration(
            maxSegmentDuration: 1_800.0,
            minSegmentDuration: 1_500.0,
            minTailDuration: 120.0
        ),
        nativeFormatsLabel: String(localized: "M4A, MP3, MPEG, WAV, AAC, FLAC, OGG, Opus, AIFF, WebM"),
        limitsLabel: String(localized: "Provider: ≤ 8 hours / 2 GB. Over 15 MB goes through the Files API. This app splits audio over 60 minutes into 30-minute segments"),
        behaviorSummary: String(localized: "M4A, MP3, MPEG, WAV, AAC, FLAC, OGG, Opus, AIFF, and WebM are uploaded as they are. Files up to 15 MB are sent inline, larger ones through the Files API. Audio over 60 minutes is split into 30-minute segments.")
    )

    /// 覆盖全部 5 家 ASR 服务商的策略列表
    static let allASRPolicies: [ASRAudioFilePolicy] = [
        zaiPolicy,
        stepFunPolicy,
        microsoftPolicy,
        googlePolicy,
        openAIPolicy,
    ]

    /// 根据服务商获取对应 ASR 音频文件策略（非 ASR 服务商回落默认兜底服务商）
    static func policy(for provider: APIProvider) -> ASRAudioFilePolicy {
        switch provider {
        case .zai:
            return zaiPolicy
        case .stepFun:
            return stepFunPolicy
        case .microsoft:
            return microsoftPolicy
        case .google:
            return googlePolicy
        case .openAI:
            return openAIPolicy
        case .deepSeek, .inception:
            return policy(for: APIProvider.fallbackProvider)
        }
    }

    /// 判断扩展名是否为当前服务商原生支持格式（忽略大小写及可选前导点）
    func supportsNativeExtension(_ ext: String) -> Bool {
        let normalized = Self.normalizeExtension(ext)
        guard !normalized.isEmpty else { return false }
        return nativeExtensions.contains(normalized)
    }

    /// 根据扩展名返回对应音频 MIME 类型；不受直接上传支持的扩展名返回 nil
    static func mimeType(forExtension ext: String) -> String? {
        switch normalizeExtension(ext) {
        case "wav":
            return "audio/wav"
        case "mp3", "mpeg", "mpga":
            return "audio/mpeg"
        case "m4a":
            return "audio/m4a"
        case "mp4":
            return "audio/mp4"
        case "flac":
            return "audio/flac"
        case "ogg":
            return "audio/ogg"
        case "opus":
            return "audio/opus"
        case "aac":
            return "audio/aac"
        case "aiff", "aif":
            return "audio/aiff"
        case "webm":
            return "audio/webm"
        default:
            return nil
        }
    }

    private static func normalizeExtension(_ ext: String) -> String {
        let trimmed = ext.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.hasPrefix(".") ? String(trimmed.dropFirst()) : trimmed
    }
}
