import Carbon.HIToolbox
import SwiftUI

/// NowBar'ni istalgan joydan ochadigan tugmalar birikmasi. Carbon: Accessibility ruxsati kerak emas va
/// boshqa ilovalarda bosilgan tugmalar o'qilmaydi, macOS faqat shu birikma haqida xabar beradi.
final class Shortcut: ObservableObject {
    struct Keys: Equatable {
        var code: UInt32
        /// Carbon ko'rinishida: cmdKey, optionKey, controlKey, shiftKey.
        var modifiers: UInt32

        /// ⌃⌥⌘N: macOS, brauzer va muharrirlarda band emas.
        static let standard = Keys(code: UInt32(kVK_ANSI_N), modifiers: UInt32(controlKey | optionKey | cmdKey))
    }

    enum Problem { case system, taken }

    static let shared = Shortcut()
    private static let onKey = "shortcut.on", keysKey = "shortcut.keys", pageKey = "shortcut.page"
    private static let signature: OSType = 0x4E42_4152 // "NBAR"

    @Published private(set) var isOn: Bool
    @Published private(set) var keys: Keys
    /// Birikma band: NowBar ochilmaydi, sozlamada shu aytiladi.
    @Published private(set) var problem: Problem?
    /// Ochiladigan sahifa (`Island.Page.key`), nil - hozir muhim bo'lgani, hover'dagi kabi.
    @Published var page: String? { didSet { defaults.set(page, forKey: Self.pageKey) } }

    private let defaults: UserDefaults
    private var action: () -> Void = {}
    private var handler: EventHandlerRef?
    private var hotKey: EventHotKeyRef?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isOn = defaults.object(forKey: Self.onKey) as? Bool ?? true
        page = defaults.string(forKey: Self.pageKey)
        let saved = defaults.array(forKey: Self.keysKey) as? [Int] ?? []
        keys = saved.count == 2 ? Keys(code: UInt32(saved[0]), modifiers: UInt32(saved[1])) : .standard
    }

    func start(_ action: @escaping () -> Void) {
        self.action = action
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            Unmanaged<Shortcut>.fromOpaque(context!).takeUnretainedValue().action()
            return noErr
        }, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), &handler)
        register()
    }

    func set(on: Bool) {
        isOn = on
        defaults.set(on, forKey: Self.onKey)
        register()
    }

    func set(_ new: Keys) {
        keys = new
        defaults.set([Int(new.code), Int(new.modifiers)], forKey: Self.keysKey)
        register()
    }

    /// Yangi birikma yozilayotganda eskisi island'ni ochib yubormasin.
    func pause() { unregister() }
    func resume() { register() }

    private func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
    }

    private func register() {
        unregister()
        problem = nil
        guard handler != nil, isOn else { return }
        // macOS'ning o'z birikmasi baribir unga ketadi, RegisterEventHotKey esa buni aytmaydi.
        if Self.isUsedBySystem(keys) { return problem = .system }
        let status = RegisterEventHotKey(keys.code, keys.modifiers, EventHotKeyID(signature: Self.signature, id: 1),
                                         GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &hotKey)
        if status != noErr { problem = .taken }
    }

    static func isUsedBySystem(_ keys: Keys) -> Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let all = list?.takeRetainedValue() as? [[String: Any]] else { return false }
        return all.contains {
            $0[kHISymbolicHotKeyEnabled] as? Bool == true && ($0[kHISymbolicHotKeyCode] as? NSNumber)?.uint32Value == keys.code
                && ($0[kHISymbolicHotKeyModifiers] as? NSNumber).map { $0.uint32Value & Self.used } == keys.modifiers
        }
    }

    private static let used = UInt32(cmdKey | optionKey | controlKey | shiftKey)
}

extension Shortcut.Keys {
    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
        kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15",
        kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]
    private static let named: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
    ]

    /// nil - bunday birikma oddiy yozishga xalaqit beradi: ⌘, ⌃ yoki ⌥ shart (F tugmalardan tashqari).
    init?(_ event: NSEvent) {
        let flags = event.modifierFlags
        var modifiers = 0
        if flags.contains(.command) { modifiers |= cmdKey }
        if flags.contains(.option) { modifiers |= optionKey }
        if flags.contains(.control) { modifiers |= controlKey }
        if flags.contains(.shift) { modifiers |= shiftKey }
        guard modifiers & ~shiftKey != 0 || Self.functionKeys[Int(event.keyCode)] != nil else { return nil }
        self.init(code: UInt32(event.keyCode), modifiers: UInt32(modifiers))
    }

    var text: String {
        let marks = [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
        return marks.filter { modifiers & UInt32($0.0) != 0 }.map(\.1).joined() + key
    }

    private var key: String {
        if let name = Self.functionKeys[Int(code)] ?? Self.named[Int(code)] { return name }
        // Harf klaviatura joylashuvidan olinadi (AZERTY'da boshqa), kirill yoqilgan bo'lsa ham lotincha.
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "?" }
        let layout = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var dead: UInt32 = 0, length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = layout.withUnsafeBytes {
            UCKeyTranslate($0.bindMemory(to: UCKeyboardLayout.self).baseAddress!, UInt16(code), UInt16(kUCKeyActionDisplay), 0,
                           UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &length, &characters)
        }
        return status == noErr && length > 0 ? String(utf16CodeUnits: characters, count: length).uppercased() : "?"
    }
}

/// Bosilsa keyingi birikmani yozib oladi. Esc - bekor qilish.
struct ShortcutRecorder: View {
    @ObservedObject var shortcut = Shortcut.shared
    @State private var monitor: Any?

    var body: some View {
        Button(monitor == nil ? shortcut.keys.text : L.shortcutPress) { monitor == nil ? record() : stop() }
            .monospacedDigit()
            .help(L.shortcutChange)
            .onDisappear(perform: stop)
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
    }

    private func record() {
        shortcut.pause()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                stop()
            } else if let keys = Shortcut.Keys(event) {
                stop()
                shortcut.set(keys)
            } else {
                NSSound.beep()
            }
            return nil
        }
    }

    private func stop() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        shortcut.resume()
    }
}

/// Sozlamalar oynasidagi bo'lim qatorlari.
struct ShortcutSettings: View {
    @ObservedObject var island: Island
    @ObservedObject private var shortcut = Shortcut.shared

    var body: some View {
        Toggle(isOn: Binding(get: { shortcut.isOn }, set: { shortcut.set(on: $0) })) {
            Text(L.shortcut)
            Text(L.shortcutNote)
        }
        if shortcut.isOn {
            LabeledContent {
                ShortcutRecorder()
            } label: {
                Text(L.shortcutKeys)
                if let problem = shortcut.problem { Text(L.shortcutProblem(problem)).foregroundStyle(.orange) }
            }
            Picker(L.shortcutPage, selection: $shortcut.page) {
                Text(L.shortcutAuto).tag(String?.none)
                ForEach(island.pages.filter { $0 != .settings }, id: \.self) { Text($0.title).tag(Optional($0.key)) }
                // Tanlangan sahifa keyin o'chirilgan bo'lsa ham ro'yxat bo'sh ko'rinmasin.
                if let page = shortcut.page, !island.pages.contains(where: { $0.key == page }) {
                    Text(island.modules[page]?.title ?? page).tag(Optional(page))
                }
            }
        }
    }
}

extension L {
    static var shortcut: String { t("Tezkor tugma", "Быстрая клавиша", "Keyboard shortcut") }
    static var shortcutNote: String {
        t("NowBar'ni istalgan joydan ochadi. ← → sahifani almashtiradi, Esc yopadi",
          "Открывает NowBar откуда угодно. ← → меняют страницу, Esc закрывает",
          "Opens NowBar from anywhere. ← → switch pages, Esc closes")
    }
    static var shortcutKeys: String { t("Birikma", "Сочетание", "Shortcut") }
    static var shortcutChange: String { t("O'zgartirish uchun bosing", "Нажмите, чтобы изменить", "Click to change") }
    static var shortcutPress: String { t("Tugmalarni bosing...", "Нажмите клавиши...", "Press the keys...") }
    static var shortcutPage: String { t("Ochiladigan sahifa", "Открывать страницу", "Page to open") }
    static var shortcutAuto: String { t("Hozir muhimi", "Самое важное сейчас", "What matters now") }
    static func shortcutProblem(_ problem: Shortcut.Problem) -> String {
        switch problem {
        case .system: return t("Buni macOS ishlatadi, boshqasini tanlang", "Занято macOS, выберите другое", "macOS uses this one, choose another")
        case .taken: return t("Boshqa ilova band qilgan, boshqasini tanlang", "Занято другим приложением, выберите другое",
                              "Another app uses this one, choose another")
        }
    }
}
