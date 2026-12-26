import Combine
import Foundation
import SwiftUI

/// Quloqchin zaryadi: `pmset -g accps -xml`, tizimning o'zi biladigan aksessuarlar ro'yxati (macOS 13 dan beri bor).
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
    static func read(uid: String, name: String) -> HeadphoneBattery {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g", "accps", "-xml"]
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return HeadphoneBattery() }
        let timeout = DispatchWorkItem { process.terminate() }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2, execute: timeout)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeout.cancel()
        return HeadphoneBattery(sources(in: String(decoding: data, as: UTF8.self)), uid: uid, name: name)
    }
}

/// Bluetooth quloqchin ulanganda nomi va zaryadini bir marta ko'rsatadi. Ulanish CoreAudio xabaridan bilinadi, taymer yo'q.
final class HeadphonesModule: IslandModule {
    typealias Device = AudioOutput.Device

    /// Zaryad ulanishdan keyin kechikib, qismlari birin-ketin keladi: ketma-ket ikki o'qish bir xil bo'lsa darhol,
    /// aks holda oxirgi urinishda bori ko'rsatiladi. Bitta ulanishga doim bitta xabar.
    private static let retries: [TimeInterval] = [0.5, 0.7, 0.8, 1, 1]
    /// Shuncha vaqt ichida qaytgan qurilma uzilmagan hisoblanadi (aloqa uzilib-ulanishi, mikrofon rejimiga o'tish).
    private static let flap: TimeInterval = 10

    private let read: (Device) -> HeadphoneBattery
    private let queue = DispatchQueue(label: "uz.khabibkhanov.nowbar.headphones", qos: .utility)
    private var subscription: AnyCancellable?
    /// nil - birinchi ro'yxat hali kelmagan: ilova ochilganda ulanib turganlar xabar qilinmaydi.
    private var connected: Set<String>?
    private var leftAt: [String: Date] = [:]
    /// Zaryadi kutilayotgan qurilma. Yangisi ulansa eskisi tashlanadi: island'da baribir bitta xabar turadi.
    private var pending: (uid: String, token: UUID)?

    init(read: @escaping (Device) -> HeadphoneBattery = { HeadphoneBattery.read(uid: $0.uid, name: $0.name) }) {
        self.read = read
        super.init(id: "headphones", symbol: "headphones", defaultOn: true)
    }

    override var title: String { L.headphones }
    override var summary: String {
        L.t("AirPods ulanganda nomi va zaryadi",
            "Имя и заряд AirPods при подключении",
            "Name and battery of AirPods when they connect")
    }

    override func start() {
        subscription = AudioOutput.shared.$devices.sink { [weak self] in self?.update($0) }
    }

    override func stop() {
        subscription = nil
        connected = nil
        leftAt = [:]
        pending = nil
    }

    func update(_ devices: [Device], now: Date = Date()) {
        let bluetooth = devices.filter { $0.isBluetooth && !$0.uid.isEmpty }
        let uids = Set(bluetooth.map(\.uid))
        defer { connected = uids }
        guard let connected else { return }
        leftAt = leftAt.filter { now.timeIntervalSince($0.value) < Self.flap }
        for uid in connected.subtracting(uids) {
            // Xabari hali chiqmagan qurilma tez qaytsa, u baribir ko'rsatilishi kerak.
            if pending?.uid == uid { pending = nil } else { leftAt[uid] = now }
        }
        guard let device = bluetooth.last(where: { !connected.contains($0.uid) && leftAt[$0.uid] == nil }) else { return }
        let token = UUID()
        pending = (device.uid, token)
        check(device, token, attempt: 0, last: HeadphoneBattery())
    }

    private func check(_ device: Device, _ token: UUID, attempt: Int, last: HeadphoneBattery) {
        queue.asyncAfter(deadline: .now() + Self.retries[attempt]) { [weak self] in
            guard let self else { return }
            let battery = self.read(device)
            DispatchQueue.main.async {
                guard self.pending?.token == token else { return }
                if (battery.isKnown && battery == last) || attempt == Self.retries.count - 1 {
                    self.pending = nil
                    // Oxirgi o'qish bo'sh chiqsa, avval ko'ringan qiymat yo'qolmasin.
                    self.post(Self.notice(device.name, battery.isKnown ? battery : last))
                } else {
                    self.check(device, token, attempt: attempt + 1, last: battery.isKnown ? battery : last)
                }
            }
        }
    }

    static func notice(_ name: String, _ battery: HeadphoneBattery) -> Notice {
        let parts = [battery.single.map { "\($0)%" }, battery.left.map { "\(L.leftBud) \($0)%" },
                     battery.right.map { "\(L.rightBud) \($0)%" }, battery.box.map { "\(L.budCase) \($0)%" }]
            .compactMap { $0 }
        return Notice(symbol: symbol(name, battery), tint: (battery.lowest ?? 100) <= 20 ? .red : .white, title: name,
                      text: parts.isEmpty ? L.headphonesConnected : parts.joined(separator: " · "))
    }

    private static func symbol(_ name: String, _ battery: HeadphoneBattery) -> String {
        if battery.isSpeaker { return "hifispeaker.fill" }
        if name.contains("AirPods Max") { return "airpodsmax" }
        if name.contains("AirPods Pro") { return "airpodspro" }
        return name.contains("AirPods") ? "airpods" : "headphones"
    }
}

extension L {
    static var headphones: String { t("Quloqchin", "Наушники", "Headphones") }
    static var headphonesConnected: String { t("Ulandi", "Подключено", "Connected") }
    static var leftBud: String { t("Chap", "Левый", "Left") }
    static var rightBud: String { t("O'ng", "Правый", "Right") }
    static var budCase: String { t("Quti", "Футляр", "Case") }
}
