import Foundation

/// 可选的本机默认值：Resources/LocalDefaults.json（Git 忽略，仓库里没有）。不放密钥。
nonisolated struct LocalDefaults: Decodable, Sendable {
    /// 钥匙串里存 API key 用的服务名
    var keychainService: String?
    /// 不显示「AI 生成的结果可能有误」说明
    var hidesAIContentNotice: Bool?
    /// 开始 / 结束录音的提示音，放在 Resources/Sounds 里的文件名，按顺序取第一个能播放的
    var startSounds: [String]?
    var stopSounds: [String]?

    static let shared: LocalDefaults = {
        guard let url = Bundle.main.url(forResource: "LocalDefaults", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return LocalDefaults() }
        do {
            return try JSONDecoder().decode(LocalDefaults.self, from: data)
        } catch {
            assertionFailure("LocalDefaults.json 格式不对：\(error)")
            return LocalDefaults()
        }
    }()
}

nonisolated enum AppIdentity {
    /// 日志和队列名用的标识
    static let bundleID = Bundle.main.bundleIdentifier ?? "R-ASR-Dictation"
}
