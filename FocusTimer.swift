import AppKit
import Combine
import IOKit.pwr_mgt
import SwiftUI

/// Fokus va tanaffus taymeri. Tugash vaqti saqlanadi, sekundlar sanalmaydi: taymer yurganda ham CPU band bo'lmaydi.
final class FocusTimer: ObservableObject {
    enum Mode: String, CaseIterable {
        case focus, rest

        /// Sukut bo'yicha davomiylik va +/- qadami, daqiqada.
        var minutes: Int { self == .focus ? 25 : 5 }
        var step: Int { self == .focus ? 5 : 1 }
        var next: Mode { self == .focus ? .rest : .focus }
        fileprivate var key: String { "timerMinutes." + rawValue }
    }

    static let shared = FocusTimer()
    private static let minutesRange = 1...180

    @Published private(set) var mode = Mode.focus
    /// Yurayotgan taymer shu vaqtda tugaydi. Pauzada va boshlanmaganda nil.
    @Published private(set) var endsAt: Date?
    /// Pauzada qolgan vaqt (soniya).
    @Published private(set) var paused: TimeInterval?
    /// Hozirgina tugagan rejim: foydalanuvchi biror tugmani bosguncha turadi, to'liq ekranda ham yo'qolib ketmaydi.
    @Published private(set) var finished: Mode?
    /// Taymer o'zi tugadi (to'xtatilgani emas).
    var onFinish: () -> Void = {}

    private var alarm: DispatchSourceTimer?

    /// Boshlangan (yurayotgan yoki pauzada).
    var isActive: Bool { endsAt != nil || paused != nil }

    var minutes: Int {
        let saved = UserDefaults.standard.integer(forKey: mode.key)
        return saved > 0 ? saved : mode.minutes
    }

    private var total: TimeInterval { Double(minutes) * 60 }

    func remaining(at date: Date) -> TimeInterval {
        if let endsAt { return max(0, endsAt.timeIntervalSince(date)) }
        return paused ?? total
    }

    /// Qolgan ulush (1 - endi boshlandi, 0 - tugadi).
    func fraction(at date: Date) -> Double { min(1, remaining(at: date) / total) }

    // MARK: Commands

    func toggle(now: Date = Date()) {
        finished = nil
        let left = remaining(at: now)
        alarm?.cancel()
        if endsAt != nil {
            paused = left
            endsAt = nil
            return
        }
        paused = nil
        let end = now.addingTimeInterval(left)
        endsAt = end
        // wallDeadline: Mac uxlab qolgan vaqt ham hisobga olinadi. asyncAfter emas: u uzoq kutishni daqiqagacha kechiktiradi.
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(wallDeadline: .now() + left, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.finish() }
        timer.resume()
        alarm = timer
    }

    func reset() {
        alarm?.cancel()
        endsAt = nil
        paused = nil
        finished = nil
    }

    func select(_ new: Mode) {
        guard new != mode || !isActive else { return } // tanlangan rejim qayta bosilsa yurayotgan taymer o'chmasin
        reset()
        mode = new
    }

    /// Davomiylik faqat taymer boshlanmaganda o'zgaradi.
    func adjust(_ direction: Int) {
        guard !isActive else { return }
        // 1 daqiqadan keyin 5 ga karrali qiymatlarga qaytadi: 1, 5, 10...
        let next = direction > 0 ? (minutes / mode.step + 1) * mode.step : (minutes - 1) / mode.step * mode.step
        finished = nil
        UserDefaults.standard.set(min(max(next, Self.minutesRange.lowerBound), Self.minutesRange.upperBound), forKey: mode.key)
        objectWillChange.send()
    }

    /// Tugagan xabar o'qildi.
    func acknowledge() { finished = nil }

    private func finish() {
        let done = mode
        select(mode.next)
        finished = done
        onFinish()
    }

    /// Dizaynni tekshirish rasmlari uchun.
    func showDemo(running: Bool) {
        reset()
        if running { endsAt = Date().addingTimeInterval(total * 0.7) }
    }
}

/// Mac va ekran o'zi uxlab qolmasin. Har ishga tushganda o'chiq: unutilgan sozlama batareyani yemasin.
final class KeepAwake: ObservableObject {
    static let shared = KeepAwake()
    @Published private(set) var isOn = false
    private var assertion = IOPMAssertionID(0)

    func set(_ on: Bool) {
        guard on != isOn else { return }
        if on {
            isOn = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                               IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                               "NowBar" as CFString, &assertion) == kIOReturnSuccess
        } else {
            IOPMAssertionRelease(assertion)
            isOn = false
        }
    }
}

/// Fokus taymeri va "Mac uxlamasin".
final class TimerModule: IslandModule {
    private let timer = FocusTimer.shared
    private var subscriptions = Set<AnyCancellable>()

    // Taymer: tanlov, gap, vaqt, gap, tugmalar. Pleyer bilan bir xil balandlikda: sahifa almashganda island sakramaydi.
    static let height = Island.expandedBody - Island.topGap - Island.bottomGap
    static let gap: CGFloat = 8
    static let segment = Island.control + 4 // Segmented: control - 4 va ichki 2+2, chekka uchun joy
    static let digits = height - segment - 2 * gap - Island.control

    init() {
        super.init(id: "timer", symbol: "timer", defaultOn: true)
        timer.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &subscriptions)
        timer.onFinish = { [weak self] in
            NSSound(named: "Glass")?.play() // to'liq ekranda island yashirin bo'lsa ham eshitiladi
            self?.post(Notice(duration: 8, page: "timer"))
        }
    }

    override var title: String { L.timer }
    override var summary: String {
        L.t("Fokus va tanaffus, Mac uxlab qolmasligi uchun tugma",
            "Фокус и перерыв, кнопка «не давать Mac уснуть»",
            "Focus and breaks, and a keep-awake button")
    }

    override func stop() {
        timer.reset()
        KeepAwake.shared.set(false)
    }

    /// Tugagan taymer ham xabari o'qilguncha faol: foydalanuvchi joyida bo'lmagan bo'lsa ham ko'radi.
    override var activity: Activity? {
        guard timer.isActive || timer.finished != nil else { return nil }
        let title = timer.finished.map { $0 == .focus ? L.focusDone : L.restDone }
            ?? (timer.mode == .focus ? L.focus : L.rest)
        return Activity(
            level: .timer,
            icon: AnyView(TimerRing().scaleEffect(1.4)),
            title: title,
            text: AnyView(TimerDigits(size: 11, weight: .regular)),
            trailing: AnyView(HStack(spacing: 0) {
                IslandControl(symbol: timer.endsAt == nil ? "play.fill" : "pause.fill", size: 14) { [timer] in timer.toggle() }
                IslandControl(symbol: "xmark", size: 12) { [timer] in timer.reset() }
            }),
            wing: AnyView(TimerRing()))
    }

    override var menuBar: MenuBarStatus? {
        let title = timer.mode == .focus ? L.focus : L.rest
        if let done = timer.finished {
            return MenuBarStatus(symbol: "timer", name: L.timer, text: "0:00", tip: done == .focus ? L.focusDone : L.restDone, active: true)
        }
        guard timer.isActive else { return MenuBarStatus(symbol: "timer", name: L.timer, tip: L.timer) }
        let left = Int(timer.remaining(at: Date()).rounded(.up))
        return MenuBarStatus(symbol: timer.endsAt == nil ? "pause.circle" : "timer", name: L.timer,
                             text: MenuBarStatus.pad(TimerDigits.text(left), to: String(timer.minutes).count),
                             tip: timer.endsAt == nil ? "\(title), \(L.pinPaused)" : title, active: true,
                             until: timer.endsAt.flatMap { left > 0 ? $0.addingTimeInterval(1 - Double(left)) : nil })
    }

    override func showDemo() { timer.showDemo(running: true) }

    override var pageHeight: CGFloat? { Self.height }
    override func page(accent: Color) -> AnyView { AnyView(TimerPage(accent: accent)) }
}

/// Yopiq island'ning o'ng qanotida ekvalayzer o'rnida: qolgan ulush halqasi va daqiqa.
struct TimerRing: View {
    private static let accent = Color(red: 1, green: 0.62, blue: 0.25)
    @ObservedObject private var timer = FocusTimer.shared

    var body: some View {
        // Halqa sekin o'zgaradi: tez-tez chizish batareyani behuda sarflardi.
        TimelineView(.periodic(from: .now, by: timer.endsAt == nil ? 3600 : 5)) { ctx in
            ZStack {
                Circle().stroke(.white.opacity(0.2), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: timer.fraction(at: ctx.date))
                    .stroke(Self.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(String(Int((timer.remaining(at: ctx.date) / 60).rounded(.up))))
                    .font(.system(size: 8, weight: .bold).monospacedDigit())
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(.white.opacity(timer.endsAt == nil ? 0.5 : 1))
                    .padding(.horizontal, 2)
            }
        }
        .frame(width: Island.coverSmall, height: Island.coverSmall)
    }
}

/// Qolgan vaqt raqamlari (taymer sahifasi va bosh sahifa).
struct TimerDigits: View {
    var size: CGFloat
    var weight: Font.Weight
    @ObservedObject private var timer = FocusTimer.shared

    static func text(_ left: Int) -> String { String(format: "%d:%02d", left / 60, left % 60) }

    var body: some View {
        TimelineView(.periodic(from: .now, by: timer.endsAt == nil ? 3600 : 0.5)) { ctx in
            let left = Int(timer.remaining(at: ctx.date).rounded(.up))
            Text(Self.text(left))
                .font(.system(size: size, weight: weight, design: .rounded).monospacedDigit())
        }
    }
}

/// Taymer sahifasi. Balandliklar TimerModule formulasiga 1:1 mos.
struct TimerPage: View {
    var accent: Color
    @ObservedObject private var timer = FocusTimer.shared
    @ObservedObject private var awake = KeepAwake.shared
    @ObservedObject private var language = Language.shared
    @State private var seen = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if let done = timer.finished {
                    Text(done == .focus ? L.focusDone : L.restDone)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(accent)
                        .lineLimit(1)
                        .transition(.opacity)
                } else {
                    let modes = FocusTimer.Mode.allCases
                    Segmented(options: modes.map { $0 == .focus ? L.focus : L.rest },
                              selected: modes.firstIndex(of: timer.mode) ?? 0, accent: accent) { timer.select(modes[$0]) }
                        .transition(.opacity)
                }
            }
            .frame(height: TimerModule.segment)
            .animation(.easeInOut(duration: 0.2), value: timer.finished)

            Color.clear.frame(height: TimerModule.gap)

            HStack(spacing: 18) {
                adjust("minus", -1)
                TimerDigits(size: 30, weight: .semibold)
                    .foregroundStyle(.white)
                    .frame(width: 110)
                adjust("plus", 1)
            }
            .frame(height: TimerModule.digits)

            Color.clear.frame(height: TimerModule.gap)

            ZStack {
                HStack(spacing: 30) {
                    IslandControl(symbol: "arrow.counterclockwise", size: 14) { timer.reset() }.help(L.reset)
                    IslandControl(symbol: timer.endsAt == nil ? "play.fill" : "pause.fill", size: 21) { timer.toggle() }
                    IslandControl(symbol: "forward.end.fill", size: 14) { timer.select(timer.mode.next) }.help(L.skip)
                }
                HStack {
                    Spacer()
                    IslandIconButton(symbol: awake.isOn ? "cup.and.saucer.fill" : "cup.and.saucer", help: L.keepAwake,
                                     highlight: awake.isOn ? accent : nil) { awake.set(!awake.isOn) }
                }
            }
            .frame(height: Island.control)
        }
        // Xabar kursor kelib ko'rilgandan keyingina o'chadi: sahifa o'zi ochilib yopilsa, qoladi.
        .onHover { if $0 { seen = true } }
        .onDisappear { if seen { timer.acknowledge() } }
    }

    private func adjust(_ symbol: String, _ direction: Int) -> some View {
        IslandIconButton(symbol: symbol, help: "") { timer.adjust(direction) }
            .opacity(timer.isActive ? 0 : 1)
            .disabled(timer.isActive)
    }
}
