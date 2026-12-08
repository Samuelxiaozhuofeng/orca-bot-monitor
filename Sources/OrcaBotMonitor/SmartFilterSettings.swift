import Foundation
import Security
import SwiftUI

/// 保存 Gemini API 钥匙的抽象（正式运行用 macOS 钥匙串，单测与假数据态用内存隔离）。
protocol SecretStoring: Sendable {
    func load() throws -> String?
    func save(_ value: String) throws
    func delete() throws
}

enum KeychainStoreError: Error, LocalizedError {
    case encodingFailed
    case osStatus(OSStatus)

    var errorDescription: String? {
        switch self {
        case .encodingFailed:
            return "钥匙编码失败"
        case .osStatus(let code):
            let msg = (SecCopyErrorMessageString(code, nil) as String?) ?? "错误码 \(code)"
            return "系统钥匙串操作失败：\(msg)"
        }
    }
}

/// 本应用专用的 macOS 钥匙串条目（只存钥匙，不写进 UserDefaults，也不写日志）。
struct KeychainSecretStore: SecretStoring {
    let service: String
    let account: String

    init(service: String = "local.orca-bot-monitor.smart-filter", account: String = "gemini-api-key") {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func load() throws -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainStoreError.osStatus(status) }
        guard let data = result as? Data, let text = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func save(_ value: String) throws {
        guard let data = value.data(using: .utf8) else { throw KeychainStoreError.encodingFailed }
        let updateStatus = SecItemUpdate(
            baseQuery as CFDictionary,
            [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            ] as CFDictionary
        )
        if updateStatus == errSecSuccess { return }
        if updateStatus == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainStoreError.osStatus(addStatus) }
            return
        }
        throw KeychainStoreError.osStatus(updateStatus)
    }

    func delete() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainStoreError.osStatus(status)
        }
    }
}

/// 单测和调试摆拍用的内存钥匙仓，不碰真实系统钥匙串。
final class MemorySecretStore: SecretStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?

    init(initial: String? = nil) {
        self.stored = initial
    }

    func load() throws -> String? {
        lock.withLock { stored }
    }

    func save(_ value: String) throws {
        lock.withLock { stored = value }
    }

    func delete() throws {
        lock.withLock { stored = nil }
    }
}

/// 最近一次判定接口失败的记录（原文 + 时间，展示在设置里，不吞错）。
struct SmartFilterLastError: Equatable {
    let message: String
    let at: Date
}

enum SmartFilterTime {
    static func stamp(_ date: Date, now: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = Calendar.current.isDate(date, inSameDayAs: now) ? "HH:mm:ss" : "MM-dd HH:mm"
        return f.string(from: date)
    }
}

/// 智能过滤开关、钥匙串状态和最近一次报错。
/// 钥匙明文只留在内存私有属性中，绝不回显到界面、不写入 UserDefaults、不写进日志。
@MainActor
final class SmartFilterSettings: ObservableObject {
    private static let enabledKey = "smartFilterEnabled"

    @Published var isEnabled: Bool {
        didSet {
            guard oldValue != isEnabled else { return }
            defaults.set(isEnabled, forKey: Self.enabledKey)
            onActiveChange?()
        }
    }
    @Published private(set) var hasKey: Bool
    @Published private(set) var keyStoreError: String?
    @Published private(set) var lastError: SmartFilterLastError?

    private let defaults: UserDefaults
    private let secrets: any SecretStoring
    private var cachedKey: String?

    var onActiveChange: (() -> Void)?

    init(defaults: UserDefaults = .standard, secrets: any SecretStoring = KeychainSecretStore()) {
        self.defaults = defaults
        self.secrets = secrets
        let savedEnabled = defaults.bool(forKey: Self.enabledKey)
        var loadedKey: String?
        var loadErr: String?
        do {
            loadedKey = try secrets.load()
        } catch {
            loadErr = error.localizedDescription
        }
        self.cachedKey = loadedKey
        self.hasKey = !(loadedKey?.isEmpty ?? true)
        self.keyStoreError = loadErr
        // 默认关；开关状态记住用户选择。
        self.isEnabled = savedEnabled
    }

    /// 只有开关打开且钥匙已填好时，智能过滤才真正生效；否则完全保持原有行为。
    var isActive: Bool {
        isEnabled && !(cachedKey?.isEmpty ?? true)
    }

    /// 仅供发请求时读取，不对外回显。
    var apiKeyForRequest: String? {
        guard isActive else { return nil }
        return cachedKey
    }

    /// 保存新钥匙到系统钥匙串（去首尾空白；不回显明文）。
    @discardableResult
    func saveKey(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            keyStoreError = "钥匙不能为空"
            return false
        }
        do {
            try secrets.save(trimmed)
            cachedKey = trimmed
            hasKey = true
            keyStoreError = nil
            lastError = nil
            onActiveChange?()
            return true
        } catch {
            keyStoreError = error.localizedDescription
            return false
        }
    }

    /// 清除系统钥匙串里的钥匙；同时关闭开关，恢复原有行为。
    @discardableResult
    func clearKey() -> Bool {
        do {
            try secrets.delete()
            cachedKey = nil
            hasKey = false
            keyStoreError = nil
            if isEnabled {
                isEnabled = false
            } else {
                onActiveChange?()
            }
            return true
        } catch {
            keyStoreError = error.localizedDescription
            return false
        }
    }

    func recordAPIError(_ message: String, at: Date = Date()) {
        lastError = SmartFilterLastError(message: message, at: at)
    }

    func clearAPIError() {
        lastError = nil
    }
}
