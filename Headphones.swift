import Combine
import Foundation
import SwiftUI

/// Tashqi qurilma zaryadi: `pmset -g accps -xml`, tizimning o'zi biladigan aksessuarlar ro'yxati (macOS 13 dan beri bor).
/// Bluetooth freymvorklari ishlatilmaydi, shuning uchun ruxsat so'ralmaydi. system_profiler tanlanmadi: u CoreBluetooth
/// orqali o'qiydi va ulangan qurilmaning zaryadini ba'zan umuman bermaydi.
struct HeadphoneBattery: Equatable {
    /// Bitta batareyali qurilma (AirPods Max, boshqa quloqchinlar). Faqat qismlar noma'lum bo'lsa.
    var single: Int?
    var left: Int?
    var right: Int?
    var box: Int?
    var isSpeaker = false

    var isKnown: Bool { single != nil || left != nil || right != nil || box != nil }
    /// Quloqdagi eng past zaryad: qutining zaryadi ogohlantirishga kirmaydi.
    var lowest: Int? { [single, left, right].compactMap { $0 }.min() }
    var isLow: Bool { (lowest ?? 100) <= 20 }
    var text: String {
        [single.map { "\($0)%" }, left.map { "\(L.leftBud) \($0)%" }, right.map { "\(L.rightBud) \($0)%" },
         box.map { "\(L.budCase) \($0)%" }].compactMap { $0 }.joined(separator: " · ")
    }

    /// Chiqish bir nechta plist'dan iborat, oldida oddiy matn qatori ham bo'lishi mumkin.
    static func sources(in output: String) -> [[String: Any]] {
        output.components(separatedBy: "<?xml").dropFirst().compactMap {
            try? PropertyListSerialization.propertyList(from: Data(("<?xml" + $0).utf8), format: nil) as? [String: Any]
        }
    }

    /// Qurilma avval manzili bo'yicha topiladi (bir xil nomli ikkita quloqchin bo'lishi mumkin), bo'lmasa nomi bo'yicha.
    init(_ sources: [[String: Any]], uid: String, name: String) {
        let address = Self.address(uid)
        func matches(_ key: String) -> [[String: Any]] {
            sources.filter { address != nil && Self.address($0[key] as? String ?? "") == address }
        }
        var found = matches("Accessory Identifier") + matches("Group Identifier")
        if found.isEmpty { found = sources.filter { $0["Name"] as? String == name && $0["Type"] as? String == "Accessory Source" } }
        // Chap, o'ng va quti alohida manba bo'lib kelsa, ularni umumiy guruh birlashtiradi.
        let groups = Set(found.compactMap { $0["Group Identifier"] as? String })
        found += sources.filter { groups.contains($0["Group Identifier"] as? String ?? "") }

        for source in found where source["Is Present"] as? Bool != false {
            isSpeaker = isSpeaker || source["Accessory Category"] as? String == "Speaker"
            add(source)
            (source["Combined Parts"] as? [[String: Any]])?.forEach { add($0) }
        }
        if left != nil || right != nil { single = nil }
    }

    init(single: Int? = nil, left: Int? = nil, right: Int? = nil, box: Int? = nil) {
        (self.single, self.left, self.right, self.box) = (single, left, right, box)
    }

    private mutating func add(_ source: [String: Any]) {
        // Ulanish paytida zaryad hali noma'lum bo'lsa 0 keladi: uni "0%" deb ko'rsatib bo'lmaydi.
        guard let now = source["Current Capacity"] as? Int, now > 0 else { return }
        let max = source["Max Capacity"] as? Int ?? 100
        guard max > 0 else { return }
        let percent = min(100, now * 100 / max)
        switch source["Part Identifier"] as? String {
        case "Left": left = percent
        case "Right": right = percent
        case "Case": box = percent
        default:
            if source["Accessory Category"] as? String == "Audio Battery Case" { box = percent } else { single = percent }
        }
    }

    /// CoreAudio "AA-BB-CC-DD-EE-FF:output", pmset "AA:BB:CC:DD:EE:FF" yozadi: 12 ta hex raqam qoladi.
    private static func address(_ text: String) -> String? {
        let hex = String(text.uppercased().filter { $0 != "-" && $0 != ":" }.prefix(12))
        return hex.count == 12 && hex.allSatisfy(\.isHexDigit) ? hex : nil
    }

    /// Asosiy oqimdan tashqarida. pmset odatda bir necha millisekundda tugaydi; osilib qolsa to'xtatiladi.
    static func readSources() -> [[String: Any]] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g", "accps", "-xml"]
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return [] }
        let timeout = DispatchWorkItem { process.terminate() }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2, execute: timeout)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeout.cancel()
        return sources(in: String(decoding: data, as: UTF8.self))
    }
}

/// Ulangan qurilmalar: ulanganda nomi va zaryadi bir marta chiqadi, zaryadi kamayganda ogohlantiradi, sahifasida hammasi turadi.
/// Ulanish tizim xabaridan bilinadi (CoreAudio va IOKit), zaryad esa qurilma ulanib turganda bir necha daqiqada bir o'qiladi.
/// Kaliti quloqchinlar davridan qolgan: o'zgartirilmaydi.
final class HeadphonesModule: IslandModule {
    /// Zaryad ulanishdan keyin kechikib, qismlari birin-ketin keladi: ketma-ket ikki o'qish bir xil bo'lsa darhol,
    /// aks holda oxirgi urinishda bori ko'rsatiladi. Bitta ulanishga doim bitta xabar.
    private static let retries: [TimeInterval] = [0.5, 0.7, 0.8, 1, 1]
    /// Shuncha vaqt ichida qaytgan qurilma uzilmagan hisoblanadi (aloqa uzilib-ulanishi, mikrofon rejimiga o'tish).
    private static let flap: TimeInterval = 10
    /// Simsiz sichqoncha va klaviatura tejash uchun uzilib, qo'l tegishi bilan qaytadi: har safar xabar chiqmasin.
    private static let inputFlap: TimeInterval = 30 * 60
    /// Kompyuterga kirilganda va uyqudan turganda hammasi birdan ulanadi: bu xabar emas.
    private static let launchQuiet: TimeInterval = 20
    private static let wakeQuiet: TimeInterval = 15
    private static let refreshInterval: TimeInterval = 5 * 60

    // Sarlavha, gap, qatorlar.
    static let gap: CGFloat = 8
    static let rowGap: CGFloat = 6
    private static let rows = 5

    @Published private(set) var devices: [Peripheral] = []
    private let read: () -> [[String: Any]]
    private let inputs = InputDevices()
    private let queue = DispatchQueue(label: "uz.khabibkhanov.nowbar.headphones", qos: .utility)
    private var subscriptions = Set<AnyCancellable>()
    private var audio: [Peripheral] = [], input: [Peripheral] = []
    private var quietUntil = Date.distantPast
    private var leftAt: [String: Date] = [:]
    /// Zaryadi kutilayotgan qurilma. Yangisi ulansa eskisi tashlanadi: island'da baribir bitta xabar turadi.
    private var pending: (id: String, token: UUID)?
    /// Oxirgi aytilgan daraja (0, 1 - 20%, 2 - 10%). Birinchi o'qish faqat eslab qolinadi.
    private var lowLevels: [String: Int] = [:]
    private var timer: Timer?

    init(read: @escaping () -> [[String: Any]] = HeadphoneBattery.readSources) {
        self.read = read
        super.init(id: "headphones", symbol: "cable.connector", defaultOn: true)
        inputs.onChange = { [weak self] in
            self?.input = $0
            self?.update()
        }
    }

    override var title: String { L.headphones }
    override var summary: String {
        L.t("Quloqchin, sichqoncha, klaviatura va boshqalar: nomi va zaryadi",
            "Наушники, мышь, клавиатура и другие: имя и заряд",
            "Headphones, mouse, keyboard and more: name and battery")
    }

    override func start() {
        quietUntil = Date() + Self.launchQuiet
        AudioOutput.shared.$devices.sink { [weak self] in
            self?.audio = $0.filter { ($0.isBluetooth || $0.isUSB) && !$0.uid.isEmpty }.map { Peripheral($0) }
            self?.update()
        }.store(in: &subscriptions)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in self?.quietUntil = Date() + Self.wakeQuiet }
            .store(in: &subscriptions)
        inputs.start()
    }

    override func stop() {
        subscriptions = []
        inputs.stop()
        timer?.invalidate()
        timer = nil
        (devices, audio, input) = ([], [], [])
        (leftAt, lowLevels) = ([:], [:])
        pending = nil
    }

    override var pageHeight: CGFloat? {
        guard !devices.isEmpty else { return nil }
        let shown = CGFloat(min(devices.count, Self.rows))
        return Island.control + Self.gap + shown * Island.homeRow + (shown - 1) * Self.rowGap
    }
    override func page(accent: Color) -> AnyView { AnyView(DevicesPage(module: self)) }

    override func showDemo() {
        devices = [
            Peripheral(id: "a", name: "AirPods Pro", kind: .headphones, battery: HeadphoneBattery(left: 80, right: 84, box: 52)),
            Peripheral(id: "b", name: "Magic Mouse", kind: .mouse, battery: HeadphoneBattery(single: 18)),
            Peripheral(id: "c", name: "MX Keys", kind: .keyboard, battery: HeadphoneBattery(single: 90)),
            Peripheral(id: "d", name: "USB Receiver", kind: .mouse),
        ]
    }

    private func update() { update(audio + input) }

    func update(_ found: [Peripheral], now: Date = Date()) {
        let old = Dictionary(devices.map { ($0.id, $0) }) { first, _ in first }
        let ids = Set(found.map(\.id))
        leftAt = leftAt.filter { now.timeIntervalSince($0.value) < Self.inputFlap }
        for id in old.keys where !ids.contains(id) {
            // Xabari hali chiqmagan qurilma tez qaytsa, u baribir ko'rsatilishi kerak.
            if pending?.id == id { pending = nil } else { leftAt[id] = now }
        }
        let new = found.map { device in
            var device = device
            if let known = old[device.id] { (device.battery, device.kind) = (known.battery, known.kind) }
            return device
        }
        if new != devices { devices = new }
        watchBatteries()
        let added = found.filter { old[$0.id] == nil }
        guard !added.isEmpty else { return }
        let fresh = added.last { device in
            leftAt[device.id].map { now.timeIntervalSince($0) >= (device.isAudio ? Self.flap : Self.inputFlap) } ?? true
        }
        guard now >= quietUntil, let device = fresh else { return refresh() }
        let token = UUID()
        pending = (device.id, token)
        check(device, token, attempt: 0, last: HeadphoneBattery())
    }

    private func check(_ device: Peripheral, _ token: UUID, attempt: Int, last: HeadphoneBattery) {
        queue.asyncAfter(deadline: .now() + Self.retries[attempt]) { [weak self] in
            guard let self else { return }
            let sources = self.read()
            let battery = HeadphoneBattery(sources, uid: device.address, name: device.name)
            DispatchQueue.main.async {
                guard self.pending?.token == token else { return }
                self.apply(sources)
                if (battery.isKnown && battery == last) || attempt == Self.retries.count - 1 {
                    self.pending = nil
                    // Oxirgi o'qish bo'sh chiqsa, avval ko'ringan qiymat yo'qolmasin.
                    self.post(Self.notice(device, battery.isKnown ? battery : last))
                } else {
                    self.check(device, token, attempt: attempt + 1, last: battery.isKnown ? battery : last)
                }
            }
        }
    }

    static func notice(_ device: Peripheral, _ battery: HeadphoneBattery) -> Notice {
        var device = device
        if battery.isSpeaker { device.kind = .speaker }
        return Notice(symbol: device.symbol, tint: battery.isLow ? .red : .white, title: device.name,
                      text: battery.isKnown ? battery.text : L.headphonesConnected)
    }

    // MARK: Zaryad

    private func watchBatteries() {
        if devices.isEmpty {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            let new = Timer(timeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in self?.refresh() }
            new.tolerance = Self.refreshInterval / 5
            RunLoop.main.add(new, forMode: .common)
            timer = new
        }
    }

    func refresh() {
        queue.async { [weak self] in
            guard let sources = self?.read() else { return }
            DispatchQueue.main.async { self?.apply(sources) }
        }
    }

    func apply(_ sources: [[String: Any]]) {
        var new = devices
        for index in new.indices {
            let device = new[index]
            let battery = HeadphoneBattery(sources, uid: device.address, name: device.name)
            // Vaqtincha noma'lum bo'lib qolsa oxirgi ma'lum qiymat turadi.
            guard battery.isKnown else { continue }
            new[index].battery = battery
            if battery.isSpeaker { new[index].kind = .speaker }
            warn(new[index])
        }
        if new != devices { devices = new }
    }

    private func warn(_ device: Peripheral) {
        guard let lowest = device.battery.lowest else { return }
        let level = lowest <= 10 ? 2 : lowest <= 20 ? 1 : 0
        let last = lowLevels[device.id]
        lowLevels[device.id] = level
        guard let last, level > last, pending?.id != device.id else { return }
        let id = device.id
        post(Notice(symbol: device.symbol, tint: .red, title: L.deviceLow(device.name), text: device.battery.text, waits: true,
                    isCurrent: { [weak self] in self?.devices.contains { $0.id == id && $0.battery.isLow } == true }))
    }
}

extension L {
    static var headphones: String { t("Ulangan qurilmalar", "Подключённые устройства", "Connected devices") }
    static var headphonesConnected: String { t("Ulandi", "Подключено", "Connected") }
    static var leftBud: String { t("Chap", "Левый", "Left") }
    static var rightBud: String { t("O'ng", "Правый", "Right") }
    static var budCase: String { t("Quti", "Футляр", "Case") }
}
