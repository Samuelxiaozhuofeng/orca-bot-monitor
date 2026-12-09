import AppKit
import Carbon.HIToolbox

/// 一个快捷键组合：按键编号 + 修饰键（Carbon 写法）。
struct HotKeyCombo: Equatable, Codable {
    var keyCode: UInt32
    var modifiers: UInt32

    /// 默认快速派活：⌥ 空格。
    static let standard = HotKeyCombo(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey))
    /// 固定截屏丢给虎鲸：⌃⇧ A。
    static let capture = HotKeyCombo(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(controlKey | shiftKey))

    /// 面板和设置里显示的样子，如「⌥ 空格」「⌃⌘ K」。
    var display: String {
        var m = ""
        if modifiers & UInt32(controlKey) != 0 { m += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { m += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { m += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { m += "⌘" }
        return m + " " + Self.keyName(keyCode)
    }

    /// 至少带 ⌃ ⌥ ⌘ 之一（只按 ⇧ 或不带修饰键会和打字冲突）。
    var isUsable: Bool { modifiers & UInt32(controlKey | optionKey | cmdKey) != 0 }

    /// 从键盘事件录下组合。
    init(keyCode: UInt32, modifiers: UInt32) { self.keyCode = keyCode; self.modifiers = modifiers }
    init(event: NSEvent) { self.init(keyCode: UInt32(event.keyCode), flags: event.modifierFlags) }
    init(keyCode: UInt32, flags f: NSEvent.ModifierFlags) {
        var m: UInt32 = 0
        if f.contains(.control) { m |= UInt32(controlKey) }
        if f.contains(.option) { m |= UInt32(optionKey) }
        if f.contains(.shift) { m |= UInt32(shiftKey) }
        if f.contains(.command) { m |= UInt32(cmdKey) }
        self.init(keyCode: keyCode, modifiers: m)
    }

    static func keyName(_ code: UInt32) -> String {
        if let n = names[Int(code)] { return n }
        return "键 \(code)"
    }

    private static let names: [Int: String] = {
        var d: [Int: String] = [
            kVK_Space: "空格", kVK_Return: "回车", kVK_Tab: "Tab", kVK_Escape: "Esc", kVK_Delete: "删除",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/", kVK_ANSI_Semicolon: ";",
            kVK_ANSI_Quote: "'", kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]", kVK_ANSI_Backslash: "\\",
            kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_Grave: "`",
        ]
        let letters: [(Int, String)] = [
            (kVK_ANSI_A, "A"), (kVK_ANSI_B, "B"), (kVK_ANSI_C, "C"), (kVK_ANSI_D, "D"), (kVK_ANSI_E, "E"),
            (kVK_ANSI_F, "F"), (kVK_ANSI_G, "G"), (kVK_ANSI_H, "H"), (kVK_ANSI_I, "I"), (kVK_ANSI_J, "J"),
            (kVK_ANSI_K, "K"), (kVK_ANSI_L, "L"), (kVK_ANSI_M, "M"), (kVK_ANSI_N, "N"), (kVK_ANSI_O, "O"),
            (kVK_ANSI_P, "P"), (kVK_ANSI_Q, "Q"), (kVK_ANSI_R, "R"), (kVK_ANSI_S, "S"), (kVK_ANSI_T, "T"),
            (kVK_ANSI_U, "U"), (kVK_ANSI_V, "V"), (kVK_ANSI_W, "W"), (kVK_ANSI_X, "X"), (kVK_ANSI_Y, "Y"),
            (kVK_ANSI_Z, "Z"), (kVK_ANSI_0, "0"), (kVK_ANSI_1, "1"), (kVK_ANSI_2, "2"), (kVK_ANSI_3, "3"),
            (kVK_ANSI_4, "4"), (kVK_ANSI_5, "5"), (kVK_ANSI_6, "6"), (kVK_ANSI_7, "7"), (kVK_ANSI_8, "8"),
            (kVK_ANSI_9, "9"),
        ]
        for (k, v) in letters { d[k] = v }
        let fkeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
        for (i, k) in fkeys.enumerated() { d[k] = "F\(i + 1)" }
        return d
    }()
}

/// 多热键按 ID 分发路由器（纯 Swift，方便单测直接验证多个热键互不串台与独立注销）。
final class HotKeyRouter {
    private let lock = NSLock()
    private var nextId: UInt32 = 1
    private var handlers: [UInt32: () -> Void] = [:]

    func allocateId() -> UInt32 {
        lock.lock(); defer { lock.unlock() }
        let id = nextId
        nextId &+= 1
        if nextId == 0 { nextId = 1 }
        return id
    }

    func setHandler(id: UInt32, handler: (() -> Void)?) {
        lock.lock(); defer { lock.unlock() }
        handlers[id] = handler
    }

    func removeHandler(id: UInt32) {
        lock.lock(); defer { lock.unlock() }
        handlers.removeValue(forKey: id)
    }

    /// 触发指定 ID 的回调；返回 true 表示命中了已注册的热键。
    @discardableResult
    func dispatch(id: UInt32) -> Bool {
        lock.lock()
        let fn = handlers[id]
        lock.unlock()
        guard let fn else { return false }
        fn()
        return true
    }

    var activeIds: Set<UInt32> {
        lock.lock(); defer { lock.unlock() }
        return Set(handlers.keys)
    }
}

/// 全局快捷键（系统自带的 Carbon 热键，不需要辅助功能权限，也不引入第三方）。
/// 全应用只装一个 Carbon 事件处理器，严格按 `EventHotKeyID.id` 分发，多个热键（如 ⌥空格 与 ⌃⇧A）互不串台、各自独立注册与注销。
final class GlobalHotKey {
    static let signature: OSType = 0x4F52_4341 // 'ORCA'
    private static let router = HotKeyRouter()
    private static let handlerLock = NSLock()
    private static var handlerInstalled = false

    let id: UInt32
    private var ref: EventHotKeyRef?
    var onPress: (() -> Void)? {
        didSet {
            if ref != nil { Self.router.setHandler(id: id, handler: onPress) }
        }
    }

    init(id: UInt32? = nil) {
        self.id = id ?? Self.router.allocateId()
    }

    deinit {
        unregister()
    }

    /// 注册；被系统或别的 App 占用时返回 false。
    func register(_ combo: HotKeyCombo) -> Bool {
        unregister()
        Self.installHandlerOnce()
        let hkId = EventHotKeyID(signature: Self.signature, id: id)
        var newRef: EventHotKeyRef?
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, hkId, GetApplicationEventTarget(), 0, &newRef)
        guard status == noErr, let newRef else { return false }
        ref = newRef
        Self.router.setHandler(id: id, handler: onPress)
        return true
    }

    func unregister() {
        Self.router.removeHandler(id: id)
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }

    private static func installHandlerOnce() {
        handlerLock.lock()
        defer { handlerLock.unlock() }
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            guard let event else { return noErr }
            var hkId = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hkId
            )
            guard status == noErr, hkId.signature == GlobalHotKey.signature else { return noErr }
            let targetId = hkId.id
            DispatchQueue.main.async { _ = GlobalHotKey.router.dispatch(id: targetId) }
            return noErr
        }, 1, &spec, nil, nil)
    }
}

/// 快速派活快捷键的设置：记在本机偏好里，改了立即生效；注册失败要让主人看得见。
@MainActor
final class HotKeySettings: ObservableObject {
    private static let key = "quickDispatchHotKey"
    @Published private(set) var combo: HotKeyCombo
    /// 当前组合没注册上（被占用）时的说明。
    @Published private(set) var problem: String?
    private let hotKey = GlobalHotKey()
    private let defaults: UserDefaults
    /// 测试里不真去注册系统热键。
    private let registrar: (HotKeyCombo) -> Bool

    init(defaults: UserDefaults = .standard, registrar: ((HotKeyCombo) -> Bool)? = nil, onPress: @escaping () -> Void = {}) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key), let saved = try? JSONDecoder().decode(HotKeyCombo.self, from: data) {
            combo = saved
        } else {
            combo = .standard
        }
        let hk = hotKey
        hk.onPress = onPress
        self.registrar = registrar ?? { hk.register($0) }
        apply(combo, save: false)
    }

    /// 换成新组合：注册成功才保存，旧的随即失效；失败则保留原来的并提示。
    @discardableResult
    func change(to new: HotKeyCombo) -> Bool {
        guard new.isUsable else {
            problem = "快捷键至少要带 ⌃、⌥、⌘ 中的一个"
            resume()
            return false
        }
        let old = combo
        if registrar(new) {
            combo = new
            problem = nil
            save()
            AppLog.info("快速派活快捷键改为 \(new.display)")
            return true
        }
        problem = "「\(new.display)」被系统或别的 App 占用了，没换成；还在用「\(old.display)」"
        _ = registrar(old)
        return false
    }

    func restoreDefault() { change(to: .standard) }

    /// 录新快捷键时先停用，免得按下当前组合就弹出派活条。
    func pause() { hotKey.unregister() }
    func resume() {
        if registrar(combo) { problem = nil } else {
            problem = "快捷键「\(combo.display)」被系统或别的 App 占用了，按了没反应；去齿轮里换一个"
        }
    }

    private func apply(_ c: HotKeyCombo, save: Bool) {
        if registrar(c) { problem = nil; AppLog.info("快速派活快捷键 \(c.display) 已生效") } else {
            problem = "快捷键「\(c.display)」被系统或别的 App 占用了，按了没反应；去齿轮里换一个"
            AppLog.info("快捷键 \(c.display) 注册失败")
        }
        if save { self.save() }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(combo) { defaults.set(data, forKey: Self.key) }
    }
}
