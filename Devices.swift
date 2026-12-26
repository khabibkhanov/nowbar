import IOKit.hid
import SwiftUI

/// Mac'ga ulangan tashqi qurilma: quloqchin, sichqoncha, klaviatura, trekpad, o'yin pulti.
struct Peripheral: Identifiable, Equatable {
    enum Kind { case headphones, speaker, sound, mouse, keyboard, trackpad, controller }

    let id: String
    let name: String
    var kind: Kind
    /// Bluetooth manzili yoki CoreAudio uid'i: zaryad shu bo'yicha topiladi.
    var address = ""
    var battery = HeadphoneBattery()

    var isAudio: Bool { [.headphones, .speaker, .sound].contains(kind) }

    var symbol: String {
        switch kind {
        case .speaker: return "hifispeaker.fill"
        case .sound: return "waveform"
        case .mouse: return name.contains("Magic Mouse") ? "magicmouse.fill" : "computermouse.fill"
        case .keyboard: return "keyboard.fill"
        case .trackpad: return "rectangle.and.hand.point.up.left.fill"
        case .controller: return "gamecontroller.fill"
        case .headphones:
            if name.contains("AirPods Max") { return "airpodsmax" }
            if name.contains("AirPods Pro") { return "airpodspro" }
            return name.contains("AirPods") ? "airpods" : "headphones"
        }
    }

    /// USB ovoz qurilmasi quloqchin ham, karnay ham, monitor ham bo'lishi mumkin: turi faqat nomidan bilinadi.
    init(_ device: AudioOutput.Device) {
        let name = device.name.lowercased()
        func has(_ words: String...) -> Bool { words.contains { name.contains($0) } }
        self.init(id: "audio:" + device.uid, name: device.name,
                  kind: has("speaker", "soundbar", "display") ? .speaker
                      : device.isBluetooth || has("headphone", "headset", "earbud") ? .headphones : .sound,
                  address: device.uid)
    }

    init(id: String, name: String, kind: Kind, address: String = "", battery: HeadphoneBattery = HeadphoneBattery()) {
        (self.id, self.name, self.kind, self.address, self.battery) = (id, name, kind, address, battery)
    }
}

/// Sichqoncha, klaviatura va boshqa HID qurilmalar ro'yxati. Faqat IORegistry'dagi tavsifi o'qiladi, qurilmaning o'zi
/// ochilmaydi: Bluetooth ham, Input Monitoring ham ruxsat so'ramaydi va bosilgan tugmalar ko'rinmaydi.
final class InputDevices {
    var onChange: ([Peripheral]) -> Void = { _ in }
    private let queue = DispatchQueue(label: "uz.khabibkhanov.nowbar.devices", qos: .utility)
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private var scan: DispatchWorkItem?
    /// Bitta sichqoncha bir necha interfeys bo'lib birin-ketin paydo bo'ladi.
    private static let settle: TimeInterval = 0.6

    func start() {
        guard port == nil, let new = IONotificationPortCreate(kIOMainPortDefault) else { return }
        port = new
        IONotificationPortSetDispatchQueue(new, .main)
        for event in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            IOServiceAddMatchingNotification(new, event, IOServiceMatching(kIOHIDDeviceKey), { context, iterator in
                InputDevices.drain(iterator)
                if let context { Unmanaged<InputDevices>.fromOpaque(context).takeUnretainedValue().rescan() }
            }, Unmanaged.passUnretained(self).toOpaque(), &iterator)
            Self.drain(iterator) // o'qib bo'linmaguncha keyingi xabar kelmaydi
            iterators.append(iterator)
        }
        rescan()
    }

    func stop() {
        scan?.cancel()
        iterators.forEach { IOObjectRelease($0) }
        iterators = []
        if let port { IONotificationPortDestroy(port) }
        port = nil
    }

    deinit { stop() }

    private func rescan() {
        scan?.cancel()
        let work = DispatchWorkItem { [weak self] in
            let found = Self.read()
            DispatchQueue.main.async { if self?.port != nil { self?.onChange(found) } }
        }
        scan = work
        queue.asyncAfter(deadline: .now() + Self.settle, execute: work)
    }

    private static func drain(_ iterator: io_iterator_t) {
        while case let service = IOIteratorNext(iterator), service != 0 { IOObjectRelease(service) }
    }

    /// Bitta HID interfeysining tavsifi.
    struct Interface {
        var name = "", transport = "", serial = ""
        var isBuiltIn = false
        var vendor = 0, product = 0, location = 0
        var usages: [[Int]] = []
    }

    static func read() -> [Peripheral] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kIOHIDDeviceKey), &iterator) == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(iterator) }
        var found: [(id: UInt64, interface: Interface)] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            func value(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            var item = Interface(name: value(kIOHIDProductKey) as? String ?? "", transport: value(kIOHIDTransportKey) as? String ?? "",
                                 serial: value(kIOHIDSerialNumberKey) as? String ?? "", isBuiltIn: value("Built-In") as? Bool ?? false,
                                 vendor: value(kIOHIDVendorIDKey) as? Int ?? 0, product: value(kIOHIDProductIDKey) as? Int ?? 0,
                                 location: value(kIOHIDLocationIDKey) as? Int ?? 0)
            item.usages = [[value(kIOHIDPrimaryUsagePageKey) as? Int ?? 0, value(kIOHIDPrimaryUsageKey) as? Int ?? 0]]
                + (value(kIOHIDDeviceUsagePairsKey) as? [[String: Int]] ?? []).map {
                    [$0[kIOHIDDeviceUsagePageKey] ?? 0, $0[kIOHIDDeviceUsageKey] ?? 0]
                }
            var id: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(service, &id)
            found.append((id, item))
        }
        return devices(found.sorted { $0.id < $1.id }.map(\.interface))
    }

    /// Interfeyslarni qurilmalarga yig'adi. Mac'ning o'z klaviaturasi va dasturlar yaratgan soxta qurilmalar tushib qoladi.
    static func devices(_ interfaces: [Interface]) -> [Peripheral] {
        var order: [String] = [], groups: [String: [Interface]] = [:]
        for item in interfaces where !item.isBuiltIn && (item.transport == "USB" || item.transport.hasPrefix("Bluetooth")) {
            let id = "hid:\(item.vendor)-\(item.product)-" + (item.serial.isEmpty ? String(item.location) : item.serial)
            if groups[id] == nil { order.append(id) }
            groups[id, default: []].append(item)
        }
        return order.compactMap { id in
            let items = groups[id] ?? []
            let name = items.map(\.name).first { !$0.isEmpty } ?? ""
            guard let kind = kind(name, items.flatMap(\.usages)) else { return nil }
            return Peripheral(id: id, name: name.isEmpty ? L.device(kind) : name, kind: kind, address: items.map(\.serial).first { !$0.isEmpty } ?? "")
        }
    }

    /// O'yin sichqonchasi o'zini klaviatura deb, klaviatura esa sichqoncha deb ham ko'rsatadi: avval nomiga qaraladi,
    /// keyin birinchi interfeysga.
    private static func kind(_ name: String, _ usages: [[Int]]) -> Peripheral.Kind? {
        let kinds: [Peripheral.Kind] = usages.compactMap {
            switch $0 {
            case [kHIDPage_GenericDesktop, kHIDUsage_GD_Mouse]: return .mouse
            case [kHIDPage_GenericDesktop, kHIDUsage_GD_Keyboard], [kHIDPage_GenericDesktop, kHIDUsage_GD_Keypad]: return .keyboard
            case [kHIDPage_GenericDesktop, kHIDUsage_GD_GamePad], [kHIDPage_GenericDesktop, kHIDUsage_GD_Joystick]: return .controller
            case [kHIDPage_Digitizer, kHIDUsage_Dig_TouchPad]: return .trackpad
            default: return nil
            }
        }
        guard let first = kinds.first else { return nil }
        let name = name.lowercased()
        if name.contains("trackpad") || name.contains("touchpad") { return .trackpad }
        if name.contains("mouse"), kinds.contains(.mouse) { return .mouse }
        if name.contains("keyboard"), kinds.contains(.keyboard) { return .keyboard }
        return kinds.contains(.controller) ? .controller : first
    }
}

/// Hozir ulangan hamma narsa.
struct DevicesPage: View {
    @ObservedObject var module: HeadphonesModule
    @ObservedObject private var language = Language.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L.headphones).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                .frame(height: Island.control)
            Color.clear.frame(height: HeadphonesModule.gap)
            if Equalizer.staticMode { rows } else { ScrollView { rows }.scrollIndicators(.never) } // rasm chizishda ScrollView bo'sh chiqadi
        }
        .onAppear { if !Equalizer.staticMode { module.refresh() } }
    }

    private var rows: some View {
        VStack(spacing: HeadphonesModule.rowGap) { ForEach(module.devices) { row($0) } }
    }

    private func row(_ device: Peripheral) -> some View {
        HStack(spacing: 10) {
            Image(systemName: device.symbol)
                .font(.system(size: 15))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(device.name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                Text(L.device(device.kind)).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            // Zaryadini macOS bilmasa hech narsa yozilmaydi.
            Text(device.battery.text)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(device.battery.isLow ? .red : .white.opacity(0.7))
                .lineLimit(1)
        }
        .padding(.leading, 7)
        .padding(.trailing, 12)
        .frame(height: Island.homeRow)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: Island.coverRadius, style: .continuous))
    }
}

extension L {
    static func device(_ kind: Peripheral.Kind) -> String {
        switch kind {
        case .headphones: return t("Quloqchin", "Наушники", "Headphones")
        case .speaker: return t("Karnay", "Колонка", "Speaker")
        case .sound: return t("Ovoz qurilmasi", "Аудиоустройство", "Sound device")
        case .mouse: return t("Sichqoncha", "Мышь", "Mouse")
        case .keyboard: return t("Klaviatura", "Клавиатура", "Keyboard")
        case .trackpad: return t("Trekpad", "Трекпад", "Trackpad")
        case .controller: return t("O'yin pulti", "Геймпад", "Game controller")
        }
    }
    static func deviceLow(_ name: String) -> String { t("\(name): zaryad kam", "\(name): низкий заряд", "\(name): low battery") }
}
