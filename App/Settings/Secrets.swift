import Foundation
import Security
import SwiftUI

/// API keys the user typed in, kept in the Keychain.
enum Secrets: String {
    case youtube, musixmatch, betterLyrics, genius, paxsenix, fal, spotify

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "GMusic API keys", kSecAttrAccount as String: rawValue]
    }
    var value: String? {
        var ask = query
        ask[kSecReturnData as String] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(ask as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    /// An empty value removes the key. Returns false when the Keychain refuses.
    @discardableResult func save(_ text: String) -> Bool {
        SecItemDelete(query as CFDictionary)
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return true }
        var item = query
        item[kSecValueData as String] = Data(clean.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}

struct SecretField: View {
    let title: String
    let secret: Secrets
    @State private var text = ""
    @State private var isSaved = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                if isSaved {
                    Text("Saved").foregroundStyle(.secondary)
                    Button("Remove", role: .destructive) { secret.save(""); isSaved = false }.buttonStyle(.borderless)
                }
            }
            if !isSaved {
                HStack {
                    SecureField("Paste key", text: $text).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Save") { failed = !secret.save(text); if !failed { isSaved = true; text = "" } }
                        .buttonStyle(.borderless).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            if failed { Text("The key could not be saved.").font(.caption).foregroundStyle(.red) }
        }
        .onAppear { isSaved = secret.value != nil }
    }
}
