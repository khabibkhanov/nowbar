import Combine
import SwiftUI

/// Protsessor, xotira, disk va tarmoq holati. Faqat ochiq API'lar, ruxsat ham administrator huquqi ham kerak emas.
/// Faqat sahifa ko'rinib turganda o'lchanadi (`run`): yopiq island'da hech narsa ishlamaydi.
/// Menyu satriga qadalgan CPU bundan mustasno (`pin`).
final class SystemStats: ObservableObject {
    /// Bir lahzalik hisoblagichlar. Yuklama va tezlik ikkita o'lchov farqidan chiqadi.
    struct Counters {
        struct Traffic: Equatable { var received: UInt64, sent: UInt64 }

        var time: ContinuousClock.Instant
        /// Har bir yadro uchun CPU_STATE_MAX ta: user, system, idle, nice.
        var ticks: [UInt32]
        var network: [String: Traffic]
    }

    struct Memory {
        var used: UInt64
        /// macOS'ning o'z bahosi (Activity Monitor'dagi rang): 1 - yetarli, 2 - tig'iz, 4 - juda tig'iz.
        var pressure: Int32
    }

    struct Disk { var free: Int64, total: Int64 }

    struct Reading {
        /// nil - hali ikkinchi o'lchov yo'q.
        var cpu: Double?
        var received: Double?
        var sent: Double?
        var memory: Memory?
        var disk: Disk?
        var cpuHistory: [Double] = []
        var networkHistory: [Double] = []
    }

    static let shared = SystemStats()
    static let historyLength = 30
    /// Bundan uzoq tanaffus (sahifa yopiq turgan, Mac uxlagan) - farq hisoblanmaydi, o'lchov boshidan boshlanadi.
    private static let maxGap = 3.0
    private static let diskInterval = 30.0

    /// Bitta @Published: sahifa sekundiga bir marta chiziladi. Modul buni island'ga uzatmaydi.
    @Published private(set) var reading = Reading()
    private var last: Counters?
    private var diskTime: ContinuousClock.Instant?
    private var isDemo = false

    /// Menyu satriga qadalgan CPU. @Published emas: sahifa shu tufayli qo'shimcha chizilmasin.
    let pinned = CurrentValueSubject<Double?, Never>(nil)
    private static let pinInterval = 3.0
    private var pinTask: Task<Void, Never>?

    /// Qadalgan bo'lsa protsessor sahifa yopiqda ham, lekin siyrak o'lchanadi. Tarmoq, xotira va disk o'qilmaydi,
    /// sahifaning o'lchovi va tarixiga tegilmaydi.
    func pin(_ on: Bool) {
        pinTask?.cancel()
        pinTask = nil
        pinned.send(nil)
        guard on, !isDemo else { return }
        pinTask = Task { @MainActor [weak self] in
            var old: [UInt32]?
            while !Task.isCancelled, let self {
                let new = Self.readTicks()
                // Sahifa ochiq bo'lsa uning raqami chiqadi (`add`): ikki joyda ikki xil son turmasin.
                let pageOpen = self.last.map { Self.seconds(from: $0.time, to: .now) < 2 } ?? false
                if !pageOpen, let old, let new, let cpu = Self.load(from: old, to: new) { self.pinned.send(cpu) }
                let first = old == nil
                old = new
                try? await Task.sleep(for: .seconds(first ? 0.5 : Self.pinInterval), tolerance: .seconds(first ? 0.05 : 0.5))
            }
        }
    }

    /// Sahifaning `.task` i chaqiradi, sahifa yopilganda o'zi to'xtaydi.
    @MainActor
    func run() async {
        while !Task.isCancelled, !isDemo {
            if let counters = Self.readCounters() { add(counters, memory: Self.readMemory()) }
            if diskTime.map({ Self.seconds(from: $0, to: .now) > Self.diskInterval }) ?? true {
                diskTime = .now
                // Boshqalardan ancha sekin (5-35 ms): kam va asosiy oqimdan tashqarida o'qiladi.
                let disk = await Task.detached(priority: .utility) { Self.readDisk() }.value
                reading.disk = disk
            }
            // Birinchi farq tezroq chiqsin: sahifa ochilganda raqam uzoq kutilmaydi.
            try? await Task.sleep(for: .seconds(reading.cpu == nil ? 0.5 : 1), tolerance: .milliseconds(50))
        }
    }

    func add(_ new: Counters, memory: Memory?) {
        var next = reading
        next.memory = memory
        defer { reading = next }
        guard let old = last, case let elapsed = Self.seconds(from: old.time, to: new.time), elapsed < Self.maxGap else {
            last = new
            next = Reading(memory: memory, disk: next.disk)
            return
        }
        guard elapsed > 0.2 else { return } // sahifa almashayotganda eskisi va yangisi birga o'lchab qolishi mumkin
        last = new
        if let cpu = Self.load(from: old.ticks, to: new.ticks) {
            next.cpu = cpu
            if pinTask != nil { pinned.send(cpu) }
            next.cpuHistory = (next.cpuHistory + [cpu]).suffix(Self.historyLength)
        }
        let traffic = Self.traffic(from: old.network, to: new.network)
        let received = Double(traffic.received) / elapsed
        next.received = received
        next.sent = Double(traffic.sent) / elapsed
        next.networkHistory = (next.networkHistory + [received]).suffix(Self.historyLength)
    }

    // MARK: Hisob

    static func seconds(from: ContinuousClock.Instant, to: ContinuousClock.Instant) -> Double { (to - from) / .seconds(1) }

    /// Barcha yadrolarning o'rtacha bandligi (0...1), Activity Monitor'dagi 100% - "idle" kabi.
    /// 32 bitli hisoblagich aylanib ketadi: &- farqni baribir to'g'ri beradi.
    static func load(from old: [UInt32], to new: [UInt32]) -> Double? {
        guard old.count == new.count else { return nil }
        var idle = 0.0, total = 0.0
        for i in new.indices {
            let delta = Double(new[i] &- old[i])
            total += delta
            if i % Int(CPU_STATE_MAX) == Int(CPU_STATE_IDLE) { idle += delta }
        }
        return total > 0 ? 1 - idle / total : nil
    }

    /// Endi paydo bo'lgan interfeys keyingi o'lchovdan boshlab hisoblanadi: uning eski trafigi tezlik emas.
    static func traffic(from old: [String: Counters.Traffic], to new: [String: Counters.Traffic]) -> Counters.Traffic {
        var sum = Counters.Traffic(received: 0, sent: 0)
        for (name, now) in new {
            guard let before = old[name] else { continue }
            sum.received += delta(before.received, now.received)
            sum.sent += delta(before.sent, now.sent)
        }
        return sum
    }

    /// Hisoblagich kamaysa: 4 GB dan aylanib o'tgan yoki interfeys qayta ulanib, noldan boshlagan.
    /// Aylanishda farq kichik chiqadi, 1 GB dan kattasi - qayta ulanish.
    static func delta(_ old: UInt64, _ new: UInt64) -> UInt64 {
        if new >= old { return new - old }
        let wrapped = new + (1 << 32) &- old
        return wrapped < 1 << 30 ? wrapped : 0
    }

    // MARK: O'qish

    private static let host = mach_host_self()

    static func readCounters() -> Counters? {
        guard let ticks = readTicks(), let network = readNetwork() else { return nil }
        return Counters(time: .now, ticks: ticks, network: network)
    }

    private static func readTicks() -> [UInt32]? {
        var cores: natural_t = 0, count: mach_msg_type_number_t = 0
        var info: processor_info_array_t?
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cores, &info, &count) == KERN_SUCCESS, let info else { return nil }
        // Massivni yadro ajratadi, bo'shatish bizda: aks holda har sekundda xotira oqib ketadi.
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(count) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        return (0..<Int(count)).map { UInt32(bitPattern: info[$0]) }
    }

    /// Faqat Wi-Fi va Ethernet (en*): VPN (utun) trafigi baribir shulardan o'tadi, qo'shilsa ikki marta sanalardi.
    private static func readNetwork() -> [String: Counters.Traffic]? {
        var mib = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0 else { return nil }
        size += 4096 // ikki chaqiruv orasida yangi interfeys qo'shilishi mumkin
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &size, nil, 0) == 0 else { return nil }

        var result: [String: Counters.Traffic] = [:]
        buffer.withUnsafeBytes { bytes in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= size {
                let length = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard length > 0 else { break }
                if bytes[offset + 3] == UInt8(RTM_IFINFO2), offset + MemoryLayout<if_msghdr2>.size <= size {
                    let message = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    // Nom xabarning o'zida, sarlavhadan keyingi sockaddr_dl ichida: if_indextoname har interfeysga tizim chaqiruvi.
                    let address = offset + MemoryLayout<if_msghdr2>.size
                    let start = address + MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data)!
                    guard start <= size else { break }
                    let end = start + Int(bytes[address + MemoryLayout<sockaddr_dl>.offset(of: \.sdl_nlen)!])
                    if end <= size, case let name = String(decoding: bytes[start..<end], as: UTF8.self), name.hasPrefix("en") {
                        result[name] = .init(received: message.ifm_data.ifi_ibytes, sent: message.ifm_data.ifi_obytes)
                    }
                }
                offset += length
            }
        }
        return result
    }

    /// Activity Monitor'dagi "Memory Used": ilovalar + wired + siqilgan. Fayl keshi kirmaydi, u kerak bo'lsa bo'shaydi.
    static func readMemory() -> Memory? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        guard status == KERN_SUCCESS else { return nil }
        let internalPages = UInt64(stats.internal_page_count)
        let apps = internalPages - min(internalPages, UInt64(stats.purgeable_count))
        let pages = apps + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)

        var pressure: Int32 = 1
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &size, nil, 0) != 0 { pressure = 1 }
        return Memory(used: pages * UInt64(vm_kernel_page_size), pressure: pressure)
    }

    /// Finder ko'rsatadigan bo'sh joy: macOS o'zi tozalay oladigan fayllar ham bo'sh hisoblanadi (`df` da ular band).
    static func readDisk() -> Disk? {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeTotalCapacityKey]
        guard let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity, total > 0 else { return nil }
        // Ba'zi disklarda (APFS emas) birinchisi 0 qaytadi.
        let free = values.volumeAvailableCapacityForImportantUsage.flatMap { $0 > 0 ? $0 : nil }
            ?? Int64(values.volumeAvailableCapacity ?? 0)
        return Disk(free: free, total: Int64(total))
    }

    /// Dizaynni tekshirish rasmlari uchun.
    func showDemo() {
        isDemo = true
        // Bitta uzun ifodani eski kompilyator (CI) vaqtida tekshirib ulgurmaydi.
        func wave(_ index: Int, _ step: Double, _ size: Double) -> Double { sin(Double(index) * step) * size }
        let cpu: [Double] = (0..<Self.historyLength).map { index in
            let slow = wave(index, 1 / 2.3, 0.1), fast = wave(index, 1.7, 0.06)
            return 0.22 + slow + fast
        }
        let network: [Double] = (0..<Self.historyLength).map { index in
            let slow = wave(index, 1 / 3.1, 0.7), fast = wave(index, 1.9, 0.2)
            return 1_400_000 * (1 + slow + fast)
        }
        reading = Reading(cpu: 0.23, received: 2_400_000, sent: 186_000,
                          memory: Memory(used: 10_950_000_000, pressure: 1),
                          disk: Disk(free: 193_700_000_000, total: 494_400_000_000),
                          cpuHistory: cpu, networkHistory: network)
    }
}

/// Tizim holati sahifasi. O'lchash sahifaning o'zida: modul yoqiq turgani uchun hech narsa ishlamaydi.
final class StatsModule: IslandModule {
    // Ikki qator katak: 2 * tile + gap.
    static let tile: CGFloat = 66
    static let gap: CGFloat = 8

    private var subscriptions = Set<AnyCancellable>()
    private var pinRecent: [Double] = []
    private var pinBusy = false
    private var pinDigits = 2

    init() {
        super.init(id: "stats", symbol: "gauge.medium", defaultOn: false)
        SystemStats.shared.pinned
            .dropFirst()
            .sink { [weak self] in self?.pinSampled($0) }
            .store(in: &subscriptions)
    }

    private func pinSampled(_ cpu: Double?) {
        pinRecent = cpu.map { (pinRecent + [$0]).suffix(3) } ?? []
        // Uch o'lchov ketma-ket: bir lahzalik sakrashda belgi chiqib-yo'qolib turmasin.
        if pinRecent.count < 3 { pinBusy = pinBusy && cpu != nil }
        else if pinRecent.allSatisfy({ $0 >= 0.9 }) { pinBusy = true }
        else if pinRecent.allSatisfy({ $0 < 0.9 }) { pinBusy = false }
        // 99% va 100% orasida kenglik sakramaydi: uchinchi xona yuklama tushguncha qoladi.
        if (cpu ?? 0) >= 0.995 { pinDigits = 3 } else if (cpu ?? 0) < 0.5 { pinDigits = 2 }
        menuBarChange.send()
    }

    override var menuBar: MenuBarStatus? {
        let cpu = SystemStats.shared.pinned.value
        return MenuBarStatus(symbol: "cpu", name: L.pinCPU, text: cpu.map { MenuBarStatus.pad(L.statsPercent($0), to: pinDigits) } ?? "",
                             tip: L.pinCPU, active: pinBusy, note: L.pinCPUNote)
    }
    override func menuBarPinned(_ pinned: Bool) { SystemStats.shared.pin(pinned) }

    override var title: String { L.statsSystem }
    override var summary: String {
        L.t("Protsessor, xotira, disk va tarmoq",
            "Процессор, память, диск и сеть",
            "CPU, memory, disk and network")
    }
    override func showDemo() { SystemStats.shared.showDemo() }
    override var pageHeight: CGFloat? { 2 * Self.tile + Self.gap }
    override func page(accent: Color) -> AnyView { AnyView(StatsPage()) }
}

/// To'rtta teng katak. Rang faqat e'tibor kerak bo'lganda chiqadi va matn bilan birga: ma'nosi rangning o'zida qolmaydi.
struct StatsPage: View {
    @ObservedObject private var stats = SystemStats.shared
    @ObservedObject private var language = Language.shared

    var body: some View {
        let now = stats.reading
        VStack(spacing: StatsModule.gap) {
            HStack(spacing: StatsModule.gap) { cpu(now); memory(now.memory) }
            HStack(spacing: StatsModule.gap) { disk(now.disk); network(now) }
        }
        .task { await stats.run() }
    }

    private func cpu(_ now: SystemStats.Reading) -> some View {
        // Bir lahzalik sakrash emas, bir necha soniya davom etgan yuklama.
        let recent = now.cpuHistory.suffix(5)
        let busy = recent.count == 5 && recent.allSatisfy { $0 >= 0.9 }
        return tile("cpu", L.statsProcessor, value: now.cpu.map(L.statsPercent),
                    detail: busy ? L.statsBusy : L.statsCores(ProcessInfo.processInfo.activeProcessorCount), tint: busy ? .orange : nil) {
            Sparkline(values: now.cpuHistory, top: 1, tint: busy ? .orange : nil)
        }
    }

    private func memory(_ memory: SystemStats.Memory?) -> some View {
        let total = Double(ProcessInfo.processInfo.physicalMemory)
        let tint: Color? = memory.flatMap { $0.pressure >= 4 ? .red : $0.pressure >= 2 ? .orange : nil }
        return tile("memorychip", L.statsMemory, value: memory.map { L.statsSize(Double($0.used), base: 1024) },
                    detail: tint == nil ? L.statsOf(L.statsSize(total, base: 1024, whole: true)) : L.statsMemoryTight, tint: tint) {
            Ring(fraction: Double(memory?.used ?? 0) / total, tint: tint)
        }
    }

    private func disk(_ disk: SystemStats.Disk?) -> some View {
        let tint: Color? = disk.flatMap { $0.free < 5_000_000_000 ? .red : $0.free < 20_000_000_000 ? .orange : nil }
        return tile("internaldrive", L.statsFreeSpace, value: disk.map { L.statsSize(Double($0.free)) },
                    detail: tint == nil ? disk.map { L.statsOf(L.statsSize(Double($0.total), whole: true)) } ?? " " : L.statsDiskLow, tint: tint) {
            Ring(fraction: disk.map { 1 - Double($0.free) / Double($0.total) } ?? 0, tint: tint)
        }
    }

    private func network(_ now: SystemStats.Reading) -> some View {
        // Past chegara: bir necha KB fon trafigi grafikni to'ldirib yubormasin.
        tile("arrow.down", L.statsNetwork, value: now.received.map(L.statsSpeed), detail: "↑ " + (now.sent.map(L.statsSpeed) ?? "-"), tint: nil) {
            Sparkline(values: now.networkHistory, top: max(now.networkHistory.max() ?? 0, 200_000), tint: nil)
        }
    }

    private func tile<Graph: View>(_ symbol: String, _ title: String, value: String?, detail: String, tint: Color?,
                                   @ViewBuilder graph: () -> Graph) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Image(systemName: symbol).font(.system(size: 9.5, weight: .semibold)).accessibilityHidden(true)
                    Text(title).font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(.white.opacity(0.55))
                Text(value ?? "-")
                    .font(.system(size: 17, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(tint ?? .white.opacity(value == nil ? 0.35 : 1))
                Text(detail)
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.45))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            Spacer(minLength: 0)
            graph().accessibilityHidden(true)
        }
        .padding(.horizontal, 11)
        .frame(maxWidth: .infinity)
        .frame(height: StatsModule.tile)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: Island.coverRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// So'nggi o'lchovlar chizig'i. Yangisi o'ngda: tarix to'lguncha chap tomoni bo'sh turadi, shakl cho'zilmaydi.
private struct Sparkline: View {
    let values: [Double]
    let top: Double
    let tint: Color?
    private static let size = CGSize(width: 48, height: 26)

    var body: some View {
        let color = tint ?? .white
        ZStack {
            line(closed: true).fill(color.opacity(0.12))
            line(closed: false).stroke(color.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(alignment: .bottom) { Rectangle().fill(.white.opacity(0.12)).frame(height: 1) }
    }

    private func line(closed: Bool) -> Path {
        let step = Self.size.width / CGFloat(SystemStats.historyLength - 1)
        let points = values.enumerated().map { index, value in
            CGPoint(x: Self.size.width - CGFloat(values.count - 1 - index) * step,
                    y: Self.size.height * (1 - min(max(value / top, 0), 1)))
        }
        return Path { path in
            guard points.count > 1 else { return }
            path.addLines(points)
            guard closed else { return }
            path.addLine(to: CGPoint(x: Self.size.width, y: Self.size.height))
            path.addLine(to: CGPoint(x: points[0].x, y: Self.size.height))
        }
    }
}

/// Band ulush halqasi.
private struct Ring: View {
    let fraction: Double
    let tint: Color?

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.14), lineWidth: 4)
            Circle()
                .trim(from: 0, to: min(max(fraction, 0), 1))
                .stroke(tint ?? .white.opacity(0.7), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 30, height: 30)
    }
}

extension L {
    static var statsSystem: String { t("Tizim", "Система", "System") }
    static var statsProcessor: String { t("Protsessor", "Процессор", "CPU") }
    static var statsMemory: String { t("Xotira", "Память", "Memory") }
    static var statsFreeSpace: String { t("Bo'sh joy", "Свободно", "Free space") }
    static var statsNetwork: String { t("Tarmoq", "Сеть", "Network") }
    static var statsBusy: String { t("Yuklama yuqori", "Нагрузка", "High load") }
    static var statsMemoryTight: String { t("Xotira tig'iz", "Мало памяти", "Running low") }
    static var statsDiskLow: String { t("Joy kam qoldi", "Мало места", "Running low") }
    static func statsCores(_ count: Int) -> String { t("\(count) yadro", "Ядер: \(count)", "\(count) cores") }
    static func statsOf(_ total: String) -> String { t("\(total) dan", "из \(total)", "of \(total)") }

    private static var statsLocale: Locale { Locale(identifier: Language.shared.current.rawValue) }

    static func statsPercent(_ fraction: Double) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0)).locale(statsLocale))
    }

    static func statsSpeed(_ bytes: Double) -> String { statsSize(bytes) + t("/s", "/с", "/s") }

    /// Disk va tarmoq 1000 lik, xotira 1024 lik birlikda: macOS'dagi kabi. Kasr xonasi soni bir xil turadi (ByteCountFormatter
    /// "1 MB" va "1,2 MB" deb almashtirib turadi): raqam o'zgarganda matn sakramaydi.
    static func statsSize(_ bytes: Double, base: Double = 1000, whole: Bool = false) -> String {
        let units = [t("KB", "КБ", "KB"), t("MB", "МБ", "MB"), t("GB", "ГБ", "GB"), t("TB", "ТБ", "TB")]
        var value = bytes / base, unit = 0
        while value >= 999.5, unit < units.count - 1 { value /= base; unit += 1 }
        let digits = whole || unit == 0 || value >= 99.95 ? 0 : 1
        return value.formatted(.number.precision(.fractionLength(digits)).locale(statsLocale)) + "\u{a0}" + units[unit]
    }
}
