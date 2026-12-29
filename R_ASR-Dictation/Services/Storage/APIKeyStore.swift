import Foundation
import LocalAuthentication
import Security

// MARK: - API Key Source

enum APIKeySource: Equatable {
    case keychain
    case environment
}

// MARK: - API Key Status

enum APIKeyStatus: Equatable {
    case keychain
    case keychainNeedsUnlock
    case environment
    case missing
}

// MARK: - API Key Resolver

struct APIKeyResolver {
    static func resolve(for provider: APIProvider = .zai) -> (key: String, source: APIKeySource)? {
        resolve(account: provider.keychainAccount, environmentVariable: provider.envVarName)
    }

    static func resolve(account: String, environmentVariable: String) -> (key: String, source: APIKeySource)? {
        if let stored = try? KeychainAPIKeyStore.load(allowUI: true, account: account) {
            let key = stored.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty { return (key, .keychain) }
        }

        if let fromEnv = environmentValue(for: environmentVariable) {
            return (fromEnv, .environment)
        }

        return nil
    }

    static func peekStatus(for provider: APIProvider = .zai) -> APIKeyStatus {
        peekStatus(account: provider.keychainAccount, environmentVariable: provider.envVarName)
    }

    static func peekStatus(account: String, environmentVariable: String) -> APIKeyStatus {
        // 与 resolve 的优先级保持一致（Keychain > 环境变量），
        // 否则两处都配置 Key 时状态栏显示的来源与实际使用的不一致
        do {
            switch try KeychainAPIKeyStore.peek(account: account) {
            case .found:
                return .keychain
            case .requiresInteraction:
                return .keychainNeedsUnlock
            case .notFound:
                break
            }
        } catch {
            // peek 异常（如 Keychain 暂不可用）时继续检查环境变量
        }

        if environmentValue(for: environmentVariable) != nil {
            return .environment
        }
        return .missing
    }

    private static func environmentValue(for name: String) -> String? {
        let value = ProcessInfo.processInfo.environment[name]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value == "" ? nil : value
    }
}

// MARK: - Keychain API Key Store

enum KeychainAPIKeyStore {
    private static let service = LocalDefaults.shared.keychainService ?? "io.github.renato-gh.R-ASR-Dictation"

    enum PeekResult: Equatable {
        case found
        case requiresInteraction
        case notFound
    }

    static func peek(account: String = "ZAI_API_KEY") throws -> PeekResult {
        let context = LAContext()
        context.interactionNotAllowed = true

        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnAttributes: true,
            kSecMatchLimit: kSecMatchLimitOne,
            kSecUseAuthenticationContext: context,
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)

        switch status {
        case errSecItemNotFound: return .notFound
        case errSecInteractionNotAllowed: return .requiresInteraction
        case errSecSuccess: return .found
        default: throw KeychainError(status: status)
        }
    }

    static func load(allowUI: Bool, account: String = "ZAI_API_KEY") throws -> String? {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        if !allowUI {
            let context = LAContext()
            context.interactionNotAllowed = true
            query[kSecUseAuthenticationContext] = context
        }

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)

        guard status != errSecItemNotFound else { return nil }
        guard status == errSecSuccess else {
            throw KeychainError(status: status)
        }

        guard let data = item as? Data else {
            return nil
        }

        return String(data: data, encoding: .utf8)
    }

    static func save(_ key: String, account: String = "ZAI_API_KEY") throws {
        let data = Data(key.utf8)

        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]

        let attributes: [CFString: Any] = [
            kSecValueData: data,
        ]

        let status = SecItemCopyMatching(query as CFDictionary, nil)

        if status == errSecItemNotFound {
            var add: [CFString: Any] = query
            add[kSecValueData] = data
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainError(status: addStatus)
            }
            return
        }

        guard status == errSecSuccess else {
            throw KeychainError(status: status)
        }

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        guard updateStatus == errSecSuccess else {
            throw KeychainError(status: updateStatus)
        }
    }

    static func delete(account: String = "ZAI_API_KEY") throws {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]

        let status = SecItemDelete(query as CFDictionary)
        guard status != errSecItemNotFound else { return }
        guard status == errSecSuccess else {
            throw KeychainError(status: status)
        }
    }
}

// MARK: - Keychain Error

struct KeychainError: LocalizedError {
    let status: OSStatus

    var errorDescription: String? {
        if let message = SecCopyErrorMessageString(status, nil) as String? {
            return message
        }
        return String(localized: "Keychain error (\(String(status)))")
    }
}
