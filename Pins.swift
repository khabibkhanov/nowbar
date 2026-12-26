import AppKit
import Combine
import SwiftUI

/// Menyu satriga qadab qo'yiladigan holat: belgi va qisqa matn. macOS'ning o'zi ko'rsatadigan narsalar (soat, batareya,
/// Wi-Fi, ovoz...) bu yerga qo'shilmaydi.
struct MenuBarStatus: Equatable {
    let symbol: String
    /// Sozlamalardagi nomi.
    let name: String
    /// Belgi yonidagi matn. Bo'sh bo'lsa faqat belgi turadi.
    var text = ""
    /// Kursor ustiga kelganda chiqadigan yozuv, VoiceOver ham shuni o'qiydi. Har soniyada o'zgarmasin.
    var tip = ""
    /// "Faol bo'lganda" tanlangan bo'lsa, faqat shu paytda ko'rinadi.
    var active = false
    /// Matn shu vaqtda eskiradi (yurayotgan taymerda keyingi soniya).
    var until: Date?
    /// Sozlamalarda nom ostidagi izoh.
    var note: String?

    static func music(_ track: Track, active: Bool) -> MenuBarStatus {
        MenuBarStatus(symbol: "music.note", name: L.music, text: active ? track.title : "",
                      tip: active ? [track.title, track.artist].filter { !$0.isEmpty }.joined(separator: " - ") : L.nothingPlaying,
                      active: active, note: L.pinMusicNote)
    }

    var spoken: String { text.isEmpty || tip.hasPrefix(text) ? tip : "\(tip), \(text.trimmingCharacters(in: .whitespaces))" }

    /// Raqam o'zgarganda qo'shni belgilar surilmasin: yetishmagan xonalar raqam kengligidagi bo'shliq bilan to'ladi.
    static func pad(_ number: String, to digits: Int) -> String {
        String(repeating: "\u{2007}", count: max(0, digits - number.prefix(while: \.isNumber).count)) + number
    }
}

/// Nima qachon menyu satrida turishi. Sukut bo'yicha hammasi o'chiq.
final class Pins: ObservableObject {
    enum Mode: String, CaseIterable { case off, active, always }

    static let shared = Pins()
    static let music = "music"

    func mode(_ id: String) -> Mode { UserDefaults.standard.string(forKey: "pin." + id).flatMap(Mode.init) ?? .off }

    func set(_ mode: Mode, for id: String) {
        guard mode != self.mode(id) else { return }
        objectWillChange.send()
        UserDefaults.standard.set(mode.rawValue, forKey: "pin." + id)
    }

    static func shows(_ mode: Mode, active: Bool) -> Bool { mode == .always || mode == .active && active }
}

/// Menyu satridagi belgilarni yaratadi, yangilaydi va olib tashlaydi.
final class MenuBarPins {
    private let player: Player
    private let island: Island
    private let pins = Pins.shared
    private var items: [String: PinItem] = [:]
    /// Ma'lumoti so'ralayotgan modullar.
    private var fed = Set<String>()
    /// Island shu belgidan ochilgan.
    private var opened: String?
    private var tick: Timer?
    private var subscriptions = Set<AnyCancellable>()
    private let open: (Island.Page) -> Void
    private let close: () -> Void

    var isOpen: Bool { opened != nil }

    init(player: Player, island: Island, open: @escaping (Island.Page) -> Void, close: @escaping () -> Void) {
        self.player = player
        self.island = island
        self.open = open
        self.close = close
        let song = player.$display.removeDuplicates { $0.title == $1.title && $0.artist == $1.artist }
        let changes: [AnyPublisher<Void, Never>] = [
            song.map { _ in }.eraseToAnyPublisher(),
            island.$hasTrack.removeDuplicates().map { _ in }.eraseToAnyPublisher(),
            pins.objectWillChange.eraseToAnyPublisher(),
            Language.shared.objectWillChange.eraseToAnyPublisher(),
            island.modules.objectWillChange.eraseToAnyPublisher(),
        ] + island.modules.all.map { $0.menuBarChange.eraseToAnyPublisher() }
        // Xabar o'zgarishdan oldin keladi: yangi qiymat keyingi aylanishda o'qiladi.
        Publishers.MergeMany(changes)
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.update() }
            .store(in: &subscriptions)
        island.$expanded
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] expanded in
                guard let self, !expanded, !self.island.expanded else { return }
                self.opened = nil
                self.items.values.forEach { $0.setOpen(false) }
            }
            .store(in: &subscriptions)
    }

    private func update() {
        sync(Pins.music, on: true, page: .player) { .music(player.display, active: island.hasTrack) }
        for module in island.modules.all {
            let pinned = module.isOn && pins.mode(module.id) != .off
            if pinned != fed.contains(module.id) {
                if pinned { fed.insert(module.id) } else { fed.remove(module.id) }
                module.menuBarPinned(pinned)
            }
            sync(module.id, on: module.isOn, page: .module(module.id)) { module.menuBar }
        }
        // Soniya faqat taymer yurib, belgisi ko'rinib turganda sanaladi.
        tick?.invalidate()
        tick = nil
        guard let next = items.values.compactMap(\.status?.until).min() else { return }
        let timer = Timer(fire: next.addingTimeInterval(0.01), interval: 0, repeats: false) { [weak self] _ in self?.update() }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        tick = timer
    }

    private func sync(_ id: String, on: Bool, page: Island.Page, status: () -> MenuBarStatus?) {
        let mode = pins.mode(id)
        guard on, mode != .off, let status = status(), Pins.shows(mode, active: status.active) else {
            items.removeValue(forKey: id)?.remove()
            return
        }
        let item = items[id] ?? PinItem(id: id, toggle: { [weak self] in
            guard let self else { return }
            self.opened == id ? self.end(id) : self.begin(id, page)
        }, begin: { [weak self] in self?.begin(id, page) }, end: { [weak self] in self?.end(id) },
           removed: { [weak self] in self?.pins.set(.off, for: id) })
        items[id] = item
        item.show(status)
    }

    private func begin(_ id: String, _ page: Island.Page) {
        opened = id
        for (other, item) in items { item.setOpen(other == id) }
        open(page)
    }

    /// Boshqa belgi bosilganda eskisining tugashi yangisidan keyin kelishi mumkin: u ochgan sahifa yopilmasin.
    private func end(_ id: String) {
        guard opened == id else { return }
        opened = nil
        items[id]?.setOpen(false)
        close()
    }
}

/// Bitta belgi. Shrift, o'lcham va rang tizimniki: yorug', qorong'i va rangli menyu satrida macOS o'zi moslaydi.
private final class PinItem: NSObject {
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
    /// Uzun nom notch yonidagi joyni egallab olsa, macOS boshqa belgilarni yashiradi.
    private static let maxText: CGFloat = 120

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let toggle: () -> Void
    private var visibility: NSKeyValueObservation?
    /// macOS 27: PinSession (item uni ushlab turmaydi).
    private var session: AnyObject?
    private(set) var status: MenuBarStatus?

    init(id: String, toggle: @escaping () -> Void, begin: @escaping () -> Void, end: @escaping () -> Void,
         removed: @escaping () -> Void) {
        self.toggle = toggle
        super.init()
        item.behavior = .removalAllowed
        item.autosaveName = "pin." + id
        item.isVisible = true // ilgari ⌘ bilan olib tashlangan bo'lsa, macOS buni eslab qoladi
        item.button?.font = Self.font
        item.button?.imageHugsTitle = true
        visibility = item.observe(\.isVisible, options: .new) { _, change in
            guard change.newValue == false else { return }
            DispatchQueue.main.async(execute: removed) // foydalanuvchi satrdan sudrab chiqardi
        }
        #if compiler(>=6.4)
        if #available(macOS 27, *) {
            let session = PinSession(begin: begin, end: end)
            item.expandedInterfaceDelegate = session
            self.session = session
            return
        }
        #endif
        item.button?.target = self
        item.button?.action = #selector(clicked)
    }

    @objc private func clicked() { toggle() }

    func show(_ new: MenuBarStatus) {
        guard new != status, let button = item.button else { return }
        if new.symbol != status?.symbol {
            let image = NSImage(systemSymbolName: new.symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: Self.font.pointSize, weight: .regular))
            image?.isTemplate = true
            button.image = image
        }
        if new.text != status?.text {
            button.title = Self.fit(new.text)
            button.imagePosition = new.text.isEmpty ? .imageOnly : .imageLeading
        }
        // Har soniyada qayta berilsa, ochiq turgan yozuv miltillaydi.
        if new.tip != status?.tip { button.toolTip = new.tip }
        if new.spoken != status?.spoken { button.setAccessibilityLabel(new.spoken) }
        status = new
    }

    func setOpen(_ open: Bool) {
        #if compiler(>=6.4)
        if #available(macOS 27, *) {
            if !open { item.expandedInterfaceSession?.cancel() }
            return
        }
        #endif
        // Tugma bosilgach o'zi so'nadi: belgi undan keyin yoritiladi.
        DispatchQueue.main.async { [weak self] in self?.item.button?.highlight(open) }
    }

    func remove() {
        visibility = nil // o'zimiz olib tashlayapmiz, foydalanuvchi emas
        setOpen(false)
        // AppKit belgi bilan birga foydalanuvchi tanlagan joyni ham o'chiradi. Kalit nomi macOS versiyalarida farq qilishi mumkin.
        let defaults = UserDefaults.standard, name: String = item.autosaveName
        let positions = defaults.dictionaryRepresentation().filter {
            $0.key.hasPrefix("NSStatusItem") && $0.key.contains("Position") && $0.key.hasSuffix(" " + name)
        }
        NSStatusBar.system.removeStatusItem(item)
        positions.forEach { defaults.set($0.value, forKey: $0.key) }
    }

    static func fit(_ text: String) -> String {
        func width(_ s: String) -> CGFloat { (s as NSString).size(withAttributes: [.font: font]).width }
        // Bo'shliq bilan to'ldirilgan raqam o'zgarmaydi, qo'shiq nomidagi yangi qatorlar esa bitta bo'shliq bo'ladi.
        var line = text.components(separatedBy: .newlines).joined(separator: " ")
        guard width(line) > maxText else { return line }
        while !line.isEmpty, width(line + "…") > maxText { line.removeLast() }
        return line.trimmingCharacters(in: .whitespaces) + "…"
    }
}

#if compiler(>=6.4)
/// macOS 27 belgi ochgan oynaning holatini o'zi yuritadi: ikkinchi bosish, klaviatura va yoritish shundan ishlaydi.
@available(macOS 27, *)
private final class PinSession: NSObject, NSStatusItemExpandedInterfaceDelegate {
    private let begin: () -> Void
    private let end: () -> Void

    init(begin: @escaping () -> Void, end: @escaping () -> Void) {
        self.begin = begin
        self.end = end
    }

    func statusItem(_ statusItem: NSStatusItem, didBegin session: NSStatusItemExpandedInterfaceSession) { begin() }
    func statusItemDidEndExpandedInterfaceSession(_ statusItem: NSStatusItem, animated: Bool) { end() }
}
#endif

/// Sozlamalar oynasidagi "Menyu satri" bo'limi.
struct PinSettings: View {
    @ObservedObject var island: Island
    @ObservedObject private var pins = Pins.shared

    var body: some View {
        Form {
            Section {
                row(Pins.music, .music(Track(), active: false))
                ForEach(island.modules.all.filter { $0.isAvailable && $0.menuBar != nil }) { module in
                    if let status = module.menuBar { row(module.id, status, module: module) }
                }
            } footer: {
                SettingsNote(text: L.pinNote)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    /// O'chiq modul tanlansa u ham yoqiladi: aks holda tanlov hech narsa qilmasdi.
    private func row(_ id: String, _ status: MenuBarStatus, module: IslandModule? = nil) -> some View {
        Picker(selection: Binding(get: { module?.isOn == false ? .off : pins.mode(id) }, set: { mode in
            pins.set(mode, for: id)
            if mode != .off { module?.isOn = true }
        })) {
            Text(L.lyricsOff).tag(Pins.Mode.off)
            Text(L.pinActive).tag(Pins.Mode.active)
            Text(L.lyricsAlways).tag(Pins.Mode.always)
        } label: {
            Text(status.name)
            if let note = status.note { Text(note) }
        }
    }
}

extension L {
    static var pinMenuBar: String { t("Menyu satri", "Строка меню", "Menu bar") }
    static var pinActive: String { t("Faol bo'lganda", "Когда активно", "When active") }
    static var pinCPU: String { t("Protsessor yuklamasi", "Загрузка процессора", "CPU load") }
    static var pinPaused: String { t("pauza", "пауза", "paused") }
    static var pinNote: String {
        t("Bosilsa island shu sahifada ochiladi. Joyini o'zgartirish uchun ⌘ bosib suring, satrdan sudrab chiqarilsa o'chadi. Joy yetmasa macOS belgini yashirishi mumkin.",
          "Нажатие открывает остров на этой странице. Чтобы переместить значок, перетащите его с ⌘, а если вытащить его из строки, он выключится. Если места мало, macOS может его скрыть.",
          "Click one to open the island on that page. Hold ⌘ and drag to move it, or drag it out of the bar to turn it off. macOS may hide it when space runs out.")
    }
    static var pinCPUNote: String {
        t("Faol bo'lganda - yuklama bir necha soniya 90% dan oshsa.", "Когда активно - если нагрузка несколько секунд выше 90%.",
          "When active means the load stays above 90% for several seconds.")
    }
    static var pinMusicNote: String {
        if #available(macOS 26, *) {
            return t("macOS'da ham shunday belgi bor: System Settings → Menu Bar → Now Playing. Bittasini qoldiring.",
                     "В macOS есть такой же значок: Системные настройки → Строка меню → «Исполняется». Оставьте один.",
                     "macOS has one too: System Settings → Menu Bar → Now Playing. Keep just one.")
        }
        return t("macOS'da ham shunday belgi bor: System Settings → Control Center → Now Playing. Bittasini qoldiring.",
                 "В macOS есть такой же значок: Системные настройки → Пункт управления → «Исполняется». Оставьте один.",
                 "macOS has one too: System Settings → Control Center → Now Playing. Keep just one.")
    }
}
