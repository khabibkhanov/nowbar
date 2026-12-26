import Combine
import IOKit.ps
import SwiftUI

/// Quvvat manbai: zaryadlagich ulanganda va batareya kamayganda bir marta xabar beradi (ochiq IOKit, taymersiz).
final class Battery {
    struct Status: Equatable {
        var percent: Int
        var pluggedIn: Bool

        var symbol: String {
            if pluggedIn { return "battery.100percent.bolt" }
            switch percent {
            case ...12: return "battery.0percent"
            case ...37: return "battery.25percent"
            case ...62: return "battery.50percent"
            case ...87: return "battery.75percent"
            default: return "battery.100percent"
            }
        }
    }

    enum Event: Equatable {
        case charging(Int), low(Int)

        var percent: Int {
            switch self { case .charging(let percent), .low(let percent): return percent }
        }
        var isLow: Bool { if case .low = self { return true } else { return false } }
    }

    static let shared = Battery()
    private static let lowLevels = [20, 10]

    let notices = PassthroughSubject<Event, Never>()
    private var last: Status?
    private var source: CFRunLoopSource?

    /// Batareyasiz Mac'da (iMac, Mac mini) nil: sozlamasi ham ko'rsatilmaydi.
    static func read() -> Status? {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let list = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
        for item in list {
            guard let d = IOPSGetPowerSourceDescription(info, item)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let now = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0
            else { continue }
            return Status(percent: now * 100 / max, pluggedIn: d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
        }
        return nil
    }

    /// Faqat holat o'zgarganda: ulanganda yoki batareya 20% va 10% dan pastga tushganda.
    static func notice(from old: Status, to new: Status) -> Event? {
        if new.pluggedIn { return old.pluggedIn ? nil : .charging(new.percent) }
        return lowLevels.contains { new.percent <= $0 && old.percent > $0 } ? .low(new.percent) : nil
    }

    func start() {
        guard source == nil else { return }
        last = Self.read()
        guard last != nil, let new = IOPSNotificationCreateRunLoopSource({ _ in Battery.shared.changed() }, nil)?
            .takeRetainedValue() else { return }
        source = new
        CFRunLoopAddSource(CFRunLoopGetMain(), new, .defaultMode)
    }

    func stop() {
        guard let source else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
        self.source = nil
    }

    private func changed() {
        guard let new = Self.read(), let old = last, new != old else { return }
        last = new
        if let notice = Self.notice(from: old, to: new) { notices.send(notice) }
    }
}

/// Zaryad xabarlari. Sahifasi yo'q: foiz bosh sahifada turadi.
final class BatteryModule: IslandModule {
    private var subscription: AnyCancellable?

    init() {
        super.init(id: "battery", symbol: "bolt.fill", defaultOn: true)
        subscription = Battery.shared.notices.sink { [weak self] event in
            self?.post(Notice(symbol: event.isLow ? "battery.25percent" : "bolt.fill", tint: event.isLow ? .red : .green,
                              title: event.isLow ? L.batteryLow : L.charging, text: "\(event.percent)%",
                              waits: event.isLow))
        }
    }

    override var title: String { L.battery }
    override var summary: String {
        L.t("Zaryadlagich ulanganda va zaryad kamayganda xabar",
            "Сообщает о зарядке и низком заряде",
            "Tells you about charging and a low battery")
    }
    private static let hasBattery = Battery.read() != nil
    override var isAvailable: Bool { Self.hasBattery }
    override func start() { Battery.shared.start() }
    override func stop() { Battery.shared.stop() }
}
