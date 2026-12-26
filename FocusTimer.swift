import AppKit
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

    private var alarm: DispatchWorkItem?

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
        let work = DispatchWorkItem { [weak self] in self?.finish() }
        alarm = work
        // wallDeadline: Mac uxlab qolgan vaqt ham hisobga olinadi.
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + left, execute: work)
    }

    func reset() {
        alarm?.cancel()
        endsAt = nil
        paused = nil
        finished = nil
    }

    func select(_ new: Mode) {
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

/// Pleyer sahifasidagi taymer tugmasi: taymer yurganda yoki Mac uyg'oq tutilganda aksent rangda.
struct TimerButton: View {
    @ObservedObject var island: Island
    var accent: Color
    @ObservedObject private var timer = FocusTimer.shared
    @ObservedObject private var awake = KeepAwake.shared

    var body: some View {
        IslandIconButton(symbol: "timer", help: L.timer, highlight: timer.isActive || awake.isOn ? accent : nil) {
            island.page = .timer
        }
    }
}

/// Yopiq island'ning o'ng qanotida ekvalayzer o'rnida: qolgan ulush halqasi va daqiqa.
struct TimerRing: View {
    var accent: Color
    @ObservedObject private var timer = FocusTimer.shared

    var body: some View {
        // Halqa sekin o'zgaradi: tez-tez chizish batareyani behuda sarflardi.
        TimelineView(.periodic(from: .now, by: timer.endsAt == nil ? 3600 : 5)) { ctx in
            ZStack {
                Circle().stroke(.white.opacity(0.2), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: timer.fraction(at: ctx.date))
                    .stroke(accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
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

/// Taymer sahifasi. Balandligi pleyernikiga teng (Island.timerBody): sahifa almashganda island sakramaydi.
struct TimerPage: View {
    @ObservedObject var island: Island
    var accent: Color
    @ObservedObject private var timer = FocusTimer.shared
    @ObservedObject private var awake = KeepAwake.shared
    @ObservedObject private var language = Language.shared

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: island.notch.height + Island.topGap)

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
            .frame(height: Island.control + 4) // Segmented: control - 4 va ichki 2+2, chekka uchun joy
            .animation(.easeInOut(duration: 0.2), value: timer.finished)

            Color.clear.frame(height: Island.timerGap)

            HStack(spacing: 18) {
                adjust("minus", -1)
                TimelineView(.periodic(from: .now, by: timer.endsAt == nil ? 3600 : 0.5)) { ctx in
                    let left = Int(timer.remaining(at: ctx.date).rounded(.up))
                    Text(String(format: "%d:%02d", left / 60, left % 60))
                        .font(.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                        .frame(width: 110)
                }
                adjust("plus", 1)
            }
            .frame(height: Island.timerDigits)

            Color.clear.frame(height: Island.timerGap)

            ZStack {
                HStack(spacing: 30) {
                    IslandControl(symbol: "arrow.counterclockwise", size: 14) { timer.reset() }.help(L.reset)
                    IslandControl(symbol: timer.endsAt == nil ? "play.fill" : "pause.fill", size: 21) { timer.toggle() }
                    IslandControl(symbol: "forward.end.fill", size: 14) { timer.select(timer.mode.next) }.help(L.skip)
                }
                HStack {
                    IslandIconButton(symbol: "chevron.left", help: L.back) { island.page = .player }
                    Spacer()
                    IslandIconButton(symbol: awake.isOn ? "cup.and.saucer.fill" : "cup.and.saucer", help: L.keepAwake,
                                     highlight: awake.isOn ? accent : nil) { awake.set(!awake.isOn) }
                }
            }
            .frame(height: Island.control)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, Island.pad)
        .frame(width: island.expandedSize.width, height: island.expandedSize.height)
    }

    private func adjust(_ symbol: String, _ direction: Int) -> some View {
        IslandIconButton(symbol: symbol, help: "") { timer.adjust(direction) }
            .opacity(timer.isActive ? 0 : 1)
            .disabled(timer.isActive)
    }
}
