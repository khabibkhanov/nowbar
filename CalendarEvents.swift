import Combine
import EventKit
import SwiftUI

/// Bitta tadbir. EventKit'dan mustaqil: mantiq soxta tadbirlar bilan tekshiriladi.
struct CalendarEvent: Identifiable, Equatable {
    let id: String
    var calendarID = ""
    var title: String
    var start: Date
    var end: Date
    var isAllDay = false
    var color = Color.red
    /// Zoom, Meet yoki Teams havolasi.
    var link: URL?

    /// Boshlanishiga oz qoldi: bosh sahifada qator va yopiq island'da halqa turadi.
    static let lead: TimeInterval = 15 * 60
    static let noticeLead: TimeInterval = 5 * 60
    /// Kechikkan odam ham qo'shilib olsin.
    private static let grace: TimeInterval = 5 * 60

    /// Bosh sahifadan shu vaqtda ketadi. Tugashi boshlanishidan oldin yozilgan buzuq tadbir ham xato bermaydi.
    var soonEnds: Date { min(max(end, start), start.addingTimeInterval(Self.grace)) }

    func isSoon(at now: Date) -> Bool { !isAllDay && now >= start.addingTimeInterval(-Self.lead) && now < soonEnds }
    func needsNotice(at now: Date) -> Bool {
        !isAllDay && now >= start.addingTimeInterval(-Self.noticeLead) && now < start
    }
    /// "Qo'shilish" tugmasi ko'zga tashlanadigan payt.
    func isJoinable(at now: Date) -> Bool {
        link != nil && !isAllDay && now >= start.addingTimeInterval(-Self.lead) && now < end
    }

    /// Qolgan daqiqalar, 0 - boshlangan.
    func minutesLeft(at now: Date) -> Int { max(0, Int((start.timeIntervalSince(now) / 60).rounded(.up))) }

    /// Tadbir shu kunga tegishlimi. Yarim tunda tugagani keyingi kunga o'tmaydi, davomiyligi nol bo'lgani yo'qolmaydi.
    func overlaps(_ day: DateInterval) -> Bool { start < day.end && (end > day.start || start >= day.start) }

    /// Holat almashadigan vaqtlar: taymer faqat shularga qo'yiladi.
    var boundaries: [Date] {
        isAllDay ? [end] : [start.addingTimeInterval(-Self.lead), start.addingTimeInterval(-Self.noticeLead), start, soonEnds, end]
    }
}

/// Bugun yoki ertaga va undagi hali tugamagan tadbirlar.
struct CalendarDay: Equatable {
    /// Ro'yxatdagi vaqt ustuni: bir necha kunlik tadbir har kuni o'zicha ko'rinadi.
    enum When: Equatable { case allDay, at(Date), until(Date) }

    var isToday: Bool
    var interval: DateInterval
    var events: [CalendarEvent]

    func when(_ event: CalendarEvent) -> When {
        if event.isAllDay || (event.start < interval.start && event.end >= interval.end) { return .allDay }
        return event.start < interval.start ? .until(event.end) : .at(event.start)
    }

    static func upcoming(_ events: [CalendarEvent], now: Date, calendar: Calendar) -> [CalendarDay] {
        days(now: now, calendar: calendar).enumerated().compactMap { index, interval in
            var day = CalendarDay(isToday: index == 0, interval: interval, events: [])
            let own = events.filter { $0.overlaps(interval) && max($0.end, $0.start) > now }
            day.events = own.sorted {
                let first = day.when($0) == .allDay, second = day.when($1) == .allDay
                if first != second { return first }
                return ($0.start, $0.title) < ($1.start, $1.title)
            }
            return own.isEmpty ? nil : day
        }
    }

    /// Bugun va ertaga. Kun 24 soat deb olinmaydi: soat almashadigan kunlar 23 yoki 25 soatlik.
    static func days(now: Date, calendar: Calendar) -> [DateInterval] {
        let today = calendar.startOfDay(for: now)
        let edges = (0...2).map { calendar.date(byAdding: .day, value: $0, to: today) ?? today.addingTimeInterval(Double($0) * 86400) }
        return [DateInterval(start: edges[0], end: edges[1]), DateInterval(start: edges[1], end: edges[2])]
    }
}

/// Tadbir matnidan uchrashuv havolasi. EventKit uni alohida maydonda bermaydi: url, joy yoki izohda bo'ladi.
enum MeetingLink {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func find(in texts: [String?]) -> URL? {
        for case let text? in texts {
            let plain = text.replacingOccurrences(of: "&amp;", with: "&")
            let matches = detector?.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) ?? []
            for case let url? in matches.map(\.url) {
                if let link = meeting(url) { return link }
            }
        }
        return nil
    }

    /// Faqat ma'lum xizmatlarning uchrashuv manzili: taklifdagi boshqa havolalar (yordam, telefon raqamlari) emas,
    /// begona saytga o'xshatilgan manzil ham emas.
    private static func meeting(_ url: URL, unwrap: Bool = true) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(parts.scheme?.lowercased()), let host = parts.host?.lowercased() else { return nil }
        func isHost(_ names: String...) -> Bool { names.contains { host == $0 || host.hasSuffix("." + $0) } }

        // Outlook va Google havolani o'z manzili ichiga o'raydi.
        if unwrap, isHost("safelinks.protection.outlook.com") || (host == "www.google.com" && parts.path == "/url") {
            let inner = parts.queryItems?.first { $0.name == "url" || $0.name == "q" }?.value
            return inner.flatMap(URL.init(string:)).flatMap { meeting($0, unwrap: false) }
        }

        let path = parts.path
        let isMeeting: Bool
        if isHost("zoom.us", "zoomgov.com") {
            isMeeting = ["/j/", "/my/", "/w/", "/wc/"].contains { path.hasPrefix($0) }
        } else if host == "meet.google.com" {
            isMeeting = path.range(of: "^/([a-z]{3}-[a-z]{4}-[a-z]{3}|lookup/.+)$", options: .regularExpression) != nil
        } else if isHost("teams.microsoft.com", "teams.microsoft.us", "teams.cloud.microsoft", "teams.live.com") {
            isMeeting = path.hasPrefix("/l/meetup-join/") || path.hasPrefix("/meet/")
        } else {
            isMeeting = false
        }
        guard isMeeting else { return nil }
        parts.scheme = "https"
        return parts.url
    }
}

struct CalendarInfo: Identifiable, Equatable {
    let id: String
    var title: String
    var account: String
    var color: Color
}

enum CalendarAccess { case notAsked, granted, denied }

/// Tadbirlar manbai. Haqiqiysi EventKit, sinovda soxta.
protocol CalendarSource: AnyObject {
    var access: CalendarAccess { get }
    var changes: AnyPublisher<Void, Never> { get }
    /// macOS oynasini chiqaradi: faqat foydalanuvchi tugmani bosganda chaqiriladi.
    func requestAccess(_ done: @escaping () -> Void)
    func load(_ interval: DateInterval, _ done: @escaping ([CalendarInfo], [CalendarEvent]) -> Void)
    func close()
}

final class EventKitSource: CalendarSource {
    /// So'rov katta kalendarda sekin bo'lishi mumkin: asosiy oqimni to'xtatmasin. store faqat shu navbatda ishlatiladi.
    private let queue = DispatchQueue(label: "uz.khabibkhanov.nowbar.calendar", qos: .utility)
    private var store: EKEventStore?

    /// Holatni o'qish oyna chiqarmaydi. "Faqat qo'shish" ruxsati tadbirlarni o'qishga yetmaydi.
    var access: CalendarAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return .granted
        case .notDetermined: return .notAsked
        default: return .denied
        }
    }

    var changes: AnyPublisher<Void, Never> {
        NotificationCenter.default.publisher(for: .EKEventStoreChanged).map { _ in }.eraseToAnyPublisher()
    }

    func requestAccess(_ done: @escaping () -> Void) {
        let asking = EKEventStore()
        asking.requestFullAccessToEvents { _, _ in
            // asking javob kelguncha yashashi kerak.
            DispatchQueue.main.async { withExtendedLifetime(asking, done) }
        }
    }

    func load(_ interval: DateInterval, _ done: @escaping ([CalendarInfo], [CalendarEvent]) -> Void) {
        queue.async { [self] in
            let store = self.store ?? EKEventStore()
            self.store = store
            let calendars = store.calendars(for: .event).map {
                CalendarInfo(id: $0.calendarIdentifier, title: $0.title, account: $0.source?.title ?? "", color: Color(nsColor: $0.color))
            }
            let predicate = store.predicateForEvents(withStart: interval.start, end: interval.end, calendars: nil)
            let events = store.events(matching: predicate).compactMap(Self.event)
            DispatchQueue.main.async { done(calendars, events) }
        }
    }

    /// Kesh bo'shaydi; ruxsat qayta berilsa yangi store ochiladi.
    func close() { queue.async { self.store = nil } }

    /// Bekor qilingan yoki foydalanuvchi rad etgan tadbir ko'rsatilmaydi.
    private static func event(_ event: EKEvent) -> CalendarEvent? {
        guard event.status != .canceled,
              event.attendees?.contains(where: { $0.isCurrentUser && $0.participantStatus == .declined }) != true,
              let start = event.startDate, let end = event.endDate, let calendar = event.calendar else { return nil }
        // Takrorlanadigan tadbirning hamma kuni bitta identifikatorda: vaqti bilan ajraladi.
        return CalendarEvent(id: "\(event.calendarItemIdentifier) \(start.timeIntervalSince1970)",
                             calendarID: calendar.calendarIdentifier, title: event.title ?? "",
                             start: start, end: end, isAllDay: event.isAllDay, color: Color(nsColor: calendar.color),
                             link: MeetingLink.find(in: [event.url?.absoluteString, event.location, event.notes]))
    }
}

/// Bugungi va ertangi tadbirlar. So'rab turmaydi: kalendar o'zgarganda qayta o'qiydi, qolgan payt bitta taymer
/// keyingi muhim vaqtni (eslatma, boshlanish, tugash) kutadi.
final class Agenda: ObservableObject {
    static let shared = Agenda(source: EventKitSource())
    private static let hiddenKey = "calendarHidden"
    /// Ruxsat sahifasi o'zi ochilgan. Bir marta ochiladi, har ishga tushganda emas.
    private static let askedKey = "calendarAsked"

    @Published private(set) var access = CalendarAccess.notAsked
    @Published private(set) var requesting = false
    @Published private(set) var days: [CalendarDay] = []
    /// Boshlanay deb turgan (yoki hozirgina boshlangan) tadbir.
    @Published private(set) var soon: CalendarEvent?
    @Published private(set) var calendars: [CalendarInfo] = []
    @Published private(set) var hidden = Set(UserDefaults.standard.stringArray(forKey: hiddenKey) ?? [])
    /// Tadbirga oz qoldi yoki ruxsat kerak: sahifa o'zi ochilsin.
    var onAttention: () -> Void = {}
    /// Sahifani ochishga sabab hali bor: ruxsat yo'q yoki tadbir hali boshlanmagan.
    var needsAttention: Bool {
        access != .granted || events.contains { !hidden.contains($0.calendarID) && $0.needsNotice(at: now()) }
    }

    private let source: CalendarSource
    private let now: () -> Date
    private let calendar: Calendar
    private var events: [CalendarEvent] = []
    private var notified = Set<String>()
    private var subscription: AnyCancellable?
    private var alarm: DispatchSourceTimer?
    /// Eski so'rov javobi yangisini (yoki o'chirilgan modulni) bosib ketmasin.
    private var request = 0

    init(source: CalendarSource, calendar: Calendar = .autoupdatingCurrent, now: @escaping () -> Date = Date.init) {
        self.source = source
        self.calendar = calendar
        self.now = now
    }

    func start() {
        guard subscription == nil else { return }
        let system: [Notification.Name] = [.NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange]
        subscription = Publishers.MergeMany(system.map {
            NotificationCenter.default.publisher(for: $0).map { _ in }.eraseToAnyPublisher()
        } + [source.changes])
            // Sinxronlash paytida xabarlar ketma-ket keladi.
            .debounce(for: .seconds(0.5), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.reload() }
        reload()
    }

    /// `forget` - foydalanuvchi modulni o'chirdi (ilova yopilgani emas): qayta yoqsa ruxsat yana tushuntiriladi.
    func stop(forget: Bool) {
        subscription = nil
        clear()
        notified = []
        if forget { UserDefaults.standard.removeObject(forKey: Self.askedKey) }
    }

    func reload() {
        guard subscription != nil else { return }
        if access != source.access { access = source.access }
        guard access == .granted else {
            clear()
            if !UserDefaults.standard.bool(forKey: Self.askedKey) {
                UserDefaults.standard.set(true, forKey: Self.askedKey)
                onAttention()
            }
            return
        }
        UserDefaults.standard.removeObject(forKey: Self.askedKey)
        let days = CalendarDay.days(now: now(), calendar: calendar)
        request += 1
        source.load(DateInterval(start: days[0].start, end: days[1].end)) { [weak self, request] calendars, events in
            guard let self, self.request == request else { return }
            self.calendars = calendars.sorted { ($0.account, $0.title) < ($1.account, $1.title) }
            self.events = events
            self.update()
        }
    }

    /// Sahifa ochilganda: ruxsat System Settings'da o'zgargan bo'lishi mumkin.
    func checkAccess() { if access != source.access { reload() } }

    func requestAccess() {
        guard !requesting else { return }
        requesting = true
        source.requestAccess { [weak self] in
            self?.requesting = false
            self?.reload()
        }
    }

    func setShown(_ calendar: CalendarInfo, _ shown: Bool) {
        if shown { hidden.remove(calendar.id) } else { hidden.insert(calendar.id) }
        UserDefaults.standard.set(hidden.sorted(), forKey: Self.hiddenKey)
        update()
    }

    private func clear() {
        request += 1
        alarm?.cancel()
        source.close()
        events = []
        calendars = []
        days = []
        soon = nil
    }

    private func update() {
        let date = now()
        let shown = events.filter { !hidden.contains($0.calendarID) }
        days = CalendarDay.upcoming(shown, now: date, calendar: calendar)
        soon = shown.filter { $0.isSoon(at: date) }.min { ($0.start, $0.link == nil ? 1 : 0) < ($1.start, $1.link == nil ? 1 : 0) }

        let due = shown.filter { $0.needsNotice(at: date) && !notified.contains($0.id) }
        notified.formUnion(due.map(\.id))
        if !due.isEmpty { onAttention() }

        alarm?.cancel()
        guard let next = shown.flatMap(\.boundaries).filter({ $0 > date }).min() else { return }
        // wallDeadline: Mac uxlab qolgan vaqt ham hisobga olinadi.
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(wallDeadline: .now() + next.timeIntervalSince(date), leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in self?.update() }
        timer.resume()
        alarm = timer
    }

    /// Dizaynni tekshirish rasmlari uchun: manbaga murojaat qilinmaydi.
    func showDemo(access: CalendarAccess = .granted) {
        self.access = access
        guard access == .granted else { return clear() }
        let date = now(), today = calendar.startOfDay(for: date)
        // Soat butun chiqsin: 5 daqiqaga yaxlitlanadi.
        let next = Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 300).rounded(.up) * 300 + 300)
        func at(_ hour: Double) -> Date { today.addingTimeInterval((24 + hour) * 3600) }
        let link = URL(string: "https://meet.google.com/abc-defg-hij")
        events = [
            CalendarEvent(id: "1", title: L.demoMeeting, start: next, end: next.addingTimeInterval(1800), color: .orange, link: link),
            CalendarEvent(id: "2", title: L.demoReview, start: next.addingTimeInterval(5400), end: next.addingTimeInterval(9000),
                          color: .blue),
            CalendarEvent(id: "3", title: L.demoBirthday, start: at(0), end: at(24), isAllDay: true, color: .green),
            CalendarEvent(id: "4", title: L.demoPlanning, start: at(10), end: at(11), color: .blue, link: link),
        ]
        notified = ["1"]
        update()
    }
}

/// Yaqin tadbirlar. Kalendarga ruxsat kerak, shuning uchun sukut bo'yicha o'chiq.
final class CalendarModule: IslandModule {
    private let agenda = Agenda.shared
    private var subscription: AnyCancellable?

    // Sahifa: kun sarlavhasi va qatorlar, kunlar orasida dayGap. Uzun ro'yxat maxHeight ichida aylanadi.
    static let header: CGFloat = 18
    static let row: CGFloat = Island.control + 2
    static let dayGap: CGFloat = 6
    /// Pleyer bilan bir xil: bo'sh yoki qisqa ro'yxatda sahifa almashganda island sakramaydi.
    static let minHeight = Island.expandedBody - Island.topGap - Island.bottomGap
    static let maxHeight: CGFloat = 200

    static func height(_ days: [CalendarDay]) -> CGFloat {
        let rows = days.reduce(0) { $0 + header + CGFloat($1.events.count) * row }
        return min(max(rows + CGFloat(max(days.count - 1, 0)) * dayGap, minHeight), maxHeight)
    }

    init() {
        super.init(id: "calendar", symbol: "calendar", defaultOn: false)
        subscription = agenda.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        // Oddiy xabar emas, sahifa: "Qo'shilish" va "Ruxsat berish" tugmalari shu yerda.
        agenda.onAttention = { [weak self] in self?.post(Notice(duration: 8, page: "calendar", waits: true,
                                                                  isCurrent: { self?.agenda.needsAttention ?? false })) }
    }

    override var title: String { L.calendar }
    override var summary: String {
        L.t("Bugungi tadbirlar va qo'ng'iroqqa bir bosishda kirish. Kalendarga ruxsat so'raydi",
            "События дня и вход в созвон в один клик. Попросит доступ к календарю",
            "Today's events and one-click join. Asks for calendar access")
    }
    override func start() { agenda.start() }
    override func stop() { agenda.stop(forget: !isOn) }

    override var activity: Activity? {
        guard let event = agenda.soon else { return nil }
        return Activity(
            level: .timer,
            icon: AnyView(EventRing(event: event).scaleEffect(1.4)),
            title: event.title.isEmpty ? L.untitledEvent : event.title,
            text: AnyView(TimelineView(.everyMinute) { ctx in
                Text("\(L.eventStarts(event.minutesLeft(at: ctx.date))) · \(event.start.formatted(.dateTime.hour().minute()))")
            }),
            trailing: AnyView(Group {
                if let link = event.link {
                    IslandControl(symbol: "video.fill", size: 14) { NSWorkspace.shared.open(link) }.help(L.join)
                }
            }),
            wing: AnyView(EventRing(event: event)))
    }

    override var pageHeight: CGFloat? { agenda.access == .granted ? Self.height(agenda.days) : Self.minHeight }
    override func page(accent: Color) -> AnyView { AnyView(CalendarPage(accent: accent)) }
    override var settings: AnyView? { AnyView(CalendarSettings()) }
    override func showDemo() { agenda.showDemo() }
}

/// Boshlanishigacha qolgan daqiqalar halqasi: taymer halqasiga o'xshash, rangi kalendarniki.
struct EventRing: View {
    let event: CalendarEvent

    var body: some View {
        TimelineView(.everyMinute) { ctx in
            let left = event.minutesLeft(at: ctx.date)
            ZStack {
                Circle().stroke(.white.opacity(0.2), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: left == 0 ? 1 : min(1, Double(left) * 60 / CalendarEvent.lead))
                    .stroke(event.color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if left == 0 {
                    Circle().fill(event.color).frame(width: 7, height: 7)
                } else {
                    Text(String(left)).font(.system(size: 8, weight: .bold).monospacedDigit()).foregroundStyle(.white)
                }
            }
        }
        .frame(width: Island.coverSmall, height: Island.coverSmall)
    }
}

/// Kalendar sahifasi. Balandliklar CalendarModule formulasiga 1:1 mos.
struct CalendarPage: View {
    var accent: Color
    @ObservedObject private var agenda = Agenda.shared
    @ObservedObject private var language = Language.shared

    var body: some View {
        Group {
            if agenda.access != .granted {
                permission
            } else if agenda.days.isEmpty {
                Text(L.noEvents)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Sig'sa aylantirish kerak emas.
                ViewThatFits(in: .vertical) {
                    list
                    ScrollView(showsIndicators: false) { list }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .onAppear { agenda.checkAccess() }
    }

    private var list: some View {
        VStack(spacing: CalendarModule.dayGap) {
            ForEach(agenda.days, id: \.interval) { day in
                VStack(spacing: 0) {
                    HStack(spacing: 5) {
                        Text(day.isToday ? L.today : L.tomorrow).fontWeight(.semibold).foregroundStyle(.white.opacity(0.7))
                        Text(L.day(day.interval.start)).foregroundStyle(.white.opacity(0.4))
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 11))
                    .frame(height: CalendarModule.header, alignment: .top)
                    ForEach(day.events) { row($0, day) }
                }
            }
        }
    }

    private func row(_ event: CalendarEvent, _ day: CalendarDay) -> some View {
        HStack(spacing: 8) {
            Capsule().fill(event.color).frame(width: 3, height: 16)
            Text(time(day.when(event)))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.white.opacity(0.6))
                .minimumScaleFactor(0.8)
                .frame(width: 54, alignment: .leading)
            Text(event.title.isEmpty ? L.untitledEvent : event.title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white)
                .help(event.title)
            Spacer(minLength: 0)
            TimelineView(.everyMinute) { ctx in
                HStack(spacing: 8) {
                    if event.isSoon(at: ctx.date) {
                        Text(L.minutesShort(event.minutesLeft(at: ctx.date)))
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(accent)
                    }
                    if let link = event.link, day.isToday || event.isJoinable(at: ctx.date) {
                        if event.isJoinable(at: ctx.date) {
                            IslandPill(title: L.join, symbol: "video.fill", highlight: accent) { NSWorkspace.shared.open(link) }
                        } else {
                            IslandIconButton(symbol: "video.fill", help: L.join) { NSWorkspace.shared.open(link) }
                        }
                    }
                }
            }
            .fixedSize()
        }
        .lineLimit(1)
        .frame(height: CalendarModule.row)
    }

    private func time(_ when: CalendarDay.When) -> String {
        switch when {
        case .allDay: return L.allDay
        case .at(let date): return date.formatted(.dateTime.hour().minute())
        case .until(let date): return "→ " + date.formatted(.dateTime.hour().minute())
        }
    }

    /// Avval nima uchun kerakligi aytiladi, macOS oynasi faqat tugma bosilganda chiqadi.
    private var permission: some View {
        let denied = agenda.access == .denied
        return VStack(alignment: .leading, spacing: 0) {
            Text(denied ? L.calendarDenied : L.calendarWhy)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Text(denied ? L.calendarDeniedText : L.calendarWhyText)
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
            Spacer(minLength: 0)
            if denied {
                IslandPill(title: L.openSystemSettings, symbol: "gearshape.fill", highlight: accent) {
                    guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") else { return }
                    NSWorkspace.shared.open(url)
                }
            } else {
                IslandPill(title: L.allowCalendar, symbol: "checkmark", highlight: accent) { agenda.requestAccess() }
                    .disabled(agenda.requesting)
                    .opacity(agenda.requesting ? 0.5 : 1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

/// Sozlamalar oynasida: qaysi kalendarlar ko'rinsin. Yangi qo'shilgan kalendar o'zi ko'rinadi.
struct CalendarSettings: View {
    @ObservedObject private var agenda = Agenda.shared
    @ObservedObject private var language = Language.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if agenda.calendars.isEmpty {
                Text(L.calendarsNone).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            ForEach(agenda.calendars) { calendar in
                Toggle(isOn: Binding(get: { !agenda.hidden.contains(calendar.id) },
                                     set: { agenda.setShown(calendar, $0) })) {
                    HStack(spacing: 6) {
                        Circle().fill(calendar.color).frame(width: 8, height: 8)
                        Text(calendar.title)
                        Text(calendar.account).foregroundStyle(.secondary)
                    }
                    .font(.system(size: 12))
                    .lineLimit(1)
                }
                .toggleStyle(.checkbox)
            }
        }
        .onAppear { agenda.checkAccess() }
    }
}

extension L {
    static var calendar: String { t("Kalendar", "Календарь", "Calendar") }
    static var today: String { t("Bugun", "Сегодня", "Today") }
    static var tomorrow: String { t("Ertaga", "Завтра", "Tomorrow") }
    static var allDay: String { t("Kun bo'yi", "Весь день", "All day") }
    static var join: String { t("Qo'shilish", "Войти", "Join") }
    static var noEvents: String {
        t("Bugun va ertaga tadbir yo'q", "Сегодня и завтра событий нет", "No events today or tomorrow")
    }
    static var untitledEvent: String { t("Nomsiz tadbir", "Без названия", "Untitled event") }
    static func minutesShort(_ minutes: Int) -> String {
        minutes == 0 ? t("hozir", "сейчас", "now") : t("\(minutes) daq", "\(minutes) мин", "\(minutes) min")
    }
    static func eventStarts(_ minutes: Int) -> String {
        minutes == 0 ? t("Hozir boshlandi", "Уже началось", "Started")
            : t("\(minutes) daqiqadan keyin", "Через \(minutes) мин", "In \(minutes) min")
    }
    static var calendarWhy: String {
        t("Yaqin uchrashuvlar notch'da", "Ближайшие встречи у выреза", "Upcoming events at the notch")
    }
    static var calendarWhyText: String {
        t("Buning uchun NowBar Kalendar'ni o'qishi kerak. Tadbirlar hech qayerga yuborilmaydi va o'zgartirilmaydi.",
          "Для этого NowBar нужно читать Календарь. События никуда не отправляются и не изменяются.",
          "NowBar needs to read your Calendar for this. Your events are never sent anywhere or changed.")
    }
    static var allowCalendar: String { t("Ruxsat berish", "Разрешить доступ", "Allow access") }
    static var calendarDenied: String { t("Kalendarga ruxsat yo'q", "Нет доступа к Календарю", "No access to Calendar") }
    static var calendarDeniedText: String {
        t("Tizim sozlamalarida NowBar uchun to'liq ruxsatni yoqing. Yoqilgan bo'lsa, o'chirib qayta yoqing.",
          "Включите полный доступ для NowBar в Системных настройках. Если он включён, выключите и включите снова.",
          "Turn on full access for NowBar in System Settings. If it is already on, turn it off and on again.")
    }
    static var openSystemSettings: String { t("Sozlamalarni ochish", "Открыть настройки", "Open System Settings") }
    static var calendarsNone: String {
        t("Ruxsat berilgach kalendarlar shu yerda chiqadi", "Календари появятся здесь после разрешения доступа",
          "Calendars appear here once access is allowed")
    }

    // Namunaviy tadbirlar (dizayn rasmlari)
    static var demoMeeting: String { t("Jamoa yig'ilishi", "Встреча команды", "Team stand-up") }
    static var demoReview: String { t("Dizaynni ko'rib chiqish", "Обзор дизайна", "Design review") }
    static var demoBirthday: String { t("Dilnozaning tug'ilgan kuni", "День рождения Дилнозы", "Dilnoza's birthday") }
    static var demoPlanning: String { t("Haftalik reja", "План на неделю", "Weekly planning") }
}
