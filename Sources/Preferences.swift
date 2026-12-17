import AppKit
import Security
import CryptoKit
import Carbon.HIToolbox

enum Shortcut: String, CaseIterable, Codable {
    case globe = "⌃ Space", option = "⌥ Space", multi = "⌃ ⌥ Space", letter = "⌃ ⌥ G"

    var key: Int { self == .letter ? kVK_ANSI_G : kVK_Space }
    var modifiers: Int { self == .globe ? controlKey : self == .option ? optionKey : controlKey | optionKey }
    var keyFlags: NSEvent.ModifierFlags {
        self == .globe ? .control : self == .option ? .option : [.control,.option]
    }

    func matches(_ event: NSEvent) -> Bool {
        event.keyCode == key && event.modifierFlags.intersection([.control,.option,.command,.shift]) == keyFlags
    }

    func matches(_ strokes: [DesktopInput.KeyStroke]) -> Bool {
        strokes.contains { $0.down && $0.code == key && $0.flags.rawValue == keyFlags.rawValue }
    }
}

// Key repeat must never cycle the microphone while the shortcut is held.
struct ShortcutLatch {
    private var held = false
    mutating func update(pressed: Bool) -> Bool {
        defer { held = pressed }
        return pressed && !held
    }
}

struct Preferences: Codable, Equatable {
    var model = ModelConfig(provider: .chatGPT)
    var presets: [String:ModelConfig] = [:]
    var pace = Pace.balanced
    var shortcut = Shortcut.multi
    var mode = ControlMode.auto
    var instructions = ""

    mutating func choose(_ provider: Provider) {
        presets[model.provider.rawValue] = model
        model = presets[provider.rawValue] ?? ModelConfig(provider: provider)
    }
    static func load() -> Preferences {
        guard let data = UserDefaults.standard.data(forKey:"settings") else { return Preferences() }
        return decode(data)
    }
    static func decode(_ data:Data) -> Preferences {
        // Retain shortcuts, instructions and usable cloud presets when retiring local providers.
        guard var root = try? JSONSerialization.jsonObject(with:data) as? [String:Any] else { return Preferences() }
        func allowed(_ value:Any?) -> Bool {
            guard let value, let json = try? JSONSerialization.data(withJSONObject:value,options:.fragmentsAllowed),
                  let config = try? JSONDecoder().decode(ModelConfig.self,from:json),
                  (try? config.checkedEndpoint()) != nil else { return false }
            return true
        }
        let old = root["presets"] as? [String:Any] ?? [:]
        var valid = old.filter { allowed($0.value) }
        let upgrading = root["startOllama"] != nil
        if upgrading, let previous = root["model"] as? [String:Any], allowed(previous),
           let name = previous["provider"] as? String { valid[name] = previous }
        root["presets"] = valid
        // Older builds didn't persist the mode. Keep the existing model and shortcut.
        if root["mode"] == nil { root["mode"] = ControlMode.auto.rawValue }
        if upgrading || !allowed(root["model"]) {
            root["model"] = ["provider":"chatGPT","baseURL":PlanOAuth.resource,"model":"","vision":true] as [String:Any]
        }
        guard let json = try? JSONSerialization.data(withJSONObject:root),
              let settings = try? JSONDecoder().decode(Preferences.self, from:json) else { return Preferences() }
        return settings
    }
    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey:"settings") }
    }
}

extension ModelConfig {
    var scope: String {
        let hash = SHA256.hash(data: Data(baseURL.clean.utf8))
        return provider.rawValue + "-" + hash.map { String(format:"%02x",$0) }.joined()
    }
    func validate() throws { _ = try checkedEndpoint() }
}

enum Credentials {
    private static func query(_ account: String) -> [String:Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String:"local.glide.desktop",
         kSecAttrAccount as String:account]
    }
    static func read(_ config: ModelConfig) throws -> String {
        guard config.provider != .chatGPT else { throw PlanOAuth.invalid }
        return try read(named:config.scope)
    }
    static func read(named account:String) throws -> String {
        var request = query(account)
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = result as? Data, let key = String(data:data,encoding:.utf8)
        else { throw GlideError("Keychain couldn’t read this key. Re-enter it in Settings.") }
        return key
    }
    static func write(_ key: String, config: ModelConfig) throws {
        guard config.provider != .chatGPT else { throw PlanOAuth.invalid }
        try write(key,named:config.scope)
    }
    static func write(_ key:String,named account:String) throws {
        let request = query(account)
        let data = Data(key.clean.utf8)
        var status: OSStatus
        if data.isEmpty {
            status = SecItemDelete(request as CFDictionary)
            if status == errSecItemNotFound { return }
        } else {
            status = SecItemUpdate(request as CFDictionary, [kSecValueData as String:data] as CFDictionary)
            if status == errSecItemNotFound {
                var item = request
                item[kSecValueData as String] = data
                item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                status = SecItemAdd(item as CFDictionary,nil)
            }
        }
        guard status == errSecSuccess else { throw GlideError("Keychain couldn’t save this change (\(status)).") }
    }
}

enum AppLocator {
    static func find(_ name: String) -> URL? {
        let key = name.clean.lowercased()
        if key == "finder" { return NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.apple.finder") }
        let dirs = ["/System/Applications","/Applications","/System/Applications/Utilities","/Applications/Utilities",
                    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path]
        for directory in dirs {
            let root = URL(fileURLWithPath:directory,isDirectory:true)
            let names = (try? FileManager.default.contentsOfDirectory(atPath:directory)) ?? []
            if let match = names.first(where: { $0.lowercased().hasSuffix(".app") && ($0.lowercased() == key + ".app" || $0.lowercased() == key) }) {
                let url = root.appendingPathComponent(match)
                if Bundle(url:url)?.bundleIdentifier == Bundle.main.bundleIdentifier { return nil }
                return url
            }
        }
        return nil
    }
}
