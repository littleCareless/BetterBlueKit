//
//  ChinaCredentialStore.swift
//  BetterBlueKit
//
//  中国区长期凭证的安全存储（Keychain）。
//  UserDefaults 是明文 plist，不适合存放 uarsToken / tokenCode / deviceId 等会话凭证。
//

import Foundation
import Security

/// Keychain 键命名空间（按账号维度隔离）
public enum ChinaCredentialKey: String, CaseIterable, Sendable {
    /// UARS 会话 token（与 ccsp accessToken 不同凭证）
    case uarsToken = "uarsToken"
    /// UARS 登录回执中的 tokenCode
    case tokenCode = "tokenCode"
    /// 服务端分配的设备 ID（ccsp-device-id）
    case deviceId = "deviceId"
    /// 登录时用于 OAuth state 的稳定设备 UUID
    case deviceUuid = "deviceUuid"

    case renewalSession

    var legacyUserDefaultsKey: String { "kia.china.\(rawValue)" }
    var keychainAccount: String { "kia.china.\(rawValue)" }
}

/// 极简 Keychain 封装：写入/读取/删除字符串
public struct ChinaCredentialStore: Sendable {
    public static let shared = ChinaCredentialStore()

    private let service: String
    public init(service: String = "com.markschmidt.BetterBlue.china") {
        self.service = service
    }

    // MARK: - Core

    @discardableResult
    public func set(_ value: String?, for key: ChinaCredentialKey) -> Bool {
        if let value, !value.isEmpty {
            return save(value, key: key)
        } else {
            return delete(key)
        }
    }

    public func string(for key: ChinaCredentialKey) -> String? {
        if let v = stringRaw(for: key) { return v }
        // 回退：一次性迁移旧 UserDefaults 残留
        return migrateLegacyIfNeeded(key)
    }

    /// 只读 Keychain，不做任何迁移（供写后校验使用）
    func stringRaw(for key: ChinaCredentialKey) -> String? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data,
              let s = String(data: data, encoding: .utf8), !s.isEmpty else {
            return nil
        }
        return s
    }

    @discardableResult
    public func delete(_ key: ChinaCredentialKey) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.keychainAccount,
        ]
        let status = SecItemDelete(query as CFDictionary)
        UserDefaults.standard.removeObject(forKey: key.legacyUserDefaultsKey)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    /// 清除所有中国区 Keychain 凭证（退出登录时调用）
    public func clearAll() {
        for key in ChinaCredentialKey.allCases {
            _ = delete(key)
        }
    }

    // MARK: - Private

    private func save(_ value: String, key: ChinaCredentialKey) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.keychainAccount,
        ]

        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]

        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if updateStatus != errSecSuccess {
            var addQuery = baseQuery
            addQuery.merge(attributes) { _, new in new }
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            if addStatus != errSecSuccess {
                NSLog("%@", "[Keychain] add failed key=\(key.rawValue) status=\(addStatus)")
                return false
            }
        }
        // 写后回读校验：只有确实能读回来才算成功（避免"清掉明文但没写进 Keychain"）
        let verified = (stringRaw(for: key) == value)
        if !verified { NSLog("%@", "[Keychain] verify failed key=\(key.rawValue)") }
        return verified
    }

    /// 旧版本把凭证写在 UserDefaults（明文 plist）。读到即迁移并清理残留。
    private func migrateLegacyIfNeeded(_ key: ChinaCredentialKey) -> String? {
        let defaults = UserDefaults.standard
        guard let legacy = defaults.string(forKey: key.legacyUserDefaultsKey), !legacy.isEmpty else {
            return nil
        }
        if save(legacy, key: key) {
            defaults.removeObject(forKey: key.legacyUserDefaultsKey)
        }
        return legacy
    }
}
