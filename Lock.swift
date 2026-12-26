import AppKit
import Combine
import SwiftUI

/// Qulflangan ekran ustidagi oyna uchun window server "Space"i. Ochiq API yo'q: SkyLight'ning yopiq funksiyalari
/// faqat dlsym bilan olinadi. Keyingi macOS'da bittasi yo'qolsa ham `shared` nil bo'ladi va funksiya butunlay yashirinadi.
final class LockSpace {
    private typealias Connection = @convention(c) () -> Int32
    private typealias Create = @convention(c) (Int32, Int32, UInt64) -> UInt64
    private typealias SetLevel = @convention(c) (Int32, UInt64, Int32) -> Int32
    private typealias GetLevel = @convention(c) (Int32, UInt64) -> Int32
    private typealias Show = @convention(c) (Int32, CFArray) -> Void
    private typealias Move = @convention(c) (Int32, UInt64, CFArray, Int32) -> Void

    static let shared = LockSpace()

    /// Tizim qulflangan ekranda bildirishnomalarni chizadigan qatlam: qulf ekrani 300, bu uning ustida.
    private static let level: Int32 = 400
    /// Oyna shu paytgacha turgan Space'larning hamma turidan olinadi.
    private static let allSpaces: Int32 = 7

    private let connection: Connection
    private let create: Create
    private let setLevel: SetLevel
    private let getLevel: GetLevel
    private let show: Show
    private let move: Move
    /// Bir marta yaratiladi va ilova yopilguncha qoladi (oynasiz Space hech narsa sarflamaydi).
    private var space: UInt64 = 0

    private init?() {
        guard let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW) else { return nil }
        func load<T>(_ name: String, _ type: T.Type) -> T? { dlsym(library, name).map { unsafeBitCast($0, to: type) } }
        guard let connection = load("SLSMainConnectionID", Connection.self),
              let create = load("SLSSpaceCreate", Create.self),
              let setLevel = load("SLSSpaceSetAbsoluteLevel", SetLevel.self),
              let getLevel = load("SLSSpaceGetAbsoluteLevel", GetLevel.self),
              let show = load("SLSShowSpaces", Show.self),
              let move = load("SLSSpaceAddWindowsAndRemoveFromSpaces", Move.self) else { return nil }
        self.connection = connection
        self.create = create
        self.setLevel = setLevel
        self.getLevel = getLevel
        self.show = show
        self.move = move
    }

    /// false - Space tayyor emas: oyna ekranga chiqarilmasin.
    func add(_ window: NSWindow) -> Bool {
        let connection = connection()
        guard connection != 0, window.windowNumber > 0 else { return false }
        if space == 0 { space = create(connection, 1, 0) }
        guard space != 0 else { return false }
        // Funksiyalarning javobi ishonchli emas, shuning uchun daraja qayta o'qib tekshiriladi.
        _ = setLevel(connection, space, Self.level)
        guard getLevel(connection, space) == Self.level else { return false }
        show(connection, [space] as CFArray)
        move(connection, space, [window.windowNumber] as CFArray, Self.allSpaces)
        return true
    }
}

/// Qulflangan ekrandagi pleyer: oyna faqat ekran qulflangan, yoniq va musiqa bor paytda mavjud.
/// Klaviaturani hech qachon olmaydi (oddiy chegarasiz NSPanel key bo'la olmaydi): parol maydoniga xalaqit bermaydi.
final class LockPlayer: NSObject {
    struct State: Equatable {
        var locked = false
        /// Boshqa foydalanuvchiga o'tilganda false.
        var onConsole = true
        var awake = true
        var screenSaver = false
        var music = false

        var shows: Bool { locked && onConsole && awake && !screenSaver && music }
    }

    enum Playback: Equatable {
        case none, paused, playing

        init(_ track: Track) { self = track.title.isEmpty ? .none : track.isPlaying ? .playing : .paused }

        /// Pauzadan keyin pleyer shuncha turadi: davom ettirish oson, soatlab oldingi video nomi esa qulf ekranida qolmaydi.
        private static let pauseGrace: TimeInterval = 10 * 60
        /// Qo'shiq almashganda keladigan bir lahzalik "bo'sh" holat.
        private static let emptyGrace: TimeInterval = 1.5

        /// Pleyer ko'rinib turadigan vaqt. nil - cheksiz.
        var grace: TimeInterval? {
            switch self {
            case .playing: return nil
            case .paused: return Self.pauseGrace
            case .none: return Self.emptyGrace
            }
        }
    }

    /// Ochilish xabari kechikishi yoki yo'qolishi mumkin: karta ish stolida qolib ketmasligi uchun holat o'qib turiladi
    /// (faqat karta ekranda turganda).
    private static let checkInterval: TimeInterval = 0.5

    private let player: Player
    private var state = State() { didSet { if state != oldValue { sync() } } }
    private var panel: NSPanel?
    private var check: Timer?
    private var musicEnd: DispatchWorkItem?
    private var subscriptions = Set<AnyCancellable>()

    init(player: Player) { self.player = player }

    func start() {
        let session = Self.session()
        state = State(locked: session.locked, onConsole: session.onConsole)

        // deliverImmediately: NowBar hech qachon faol ilova emas, xabarlar navbatda turib qolmasin.
        for (name, selector) in [
            ("com.apple.screenIsLocked", #selector(locked)), ("com.apple.screenIsUnlocked", #selector(unlocked)),
            ("com.apple.screensaver.didstart", #selector(saverStarted)), ("com.apple.screensaver.didstop", #selector(saverStopped)),
        ] {
            DistributedNotificationCenter.default().addObserver(self, selector: selector, name: .init(name), object: nil,
                                                                suspensionBehavior: .deliverImmediately)
        }

        let workspace = NSWorkspace.shared.notificationCenter
        on(workspace, NSWorkspace.screensDidSleepNotification) { $0.state.awake = false }
        on(workspace, NSWorkspace.screensDidWakeNotification) { $0.wake() }
        on(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.state.onConsole = false }
        on(workspace, NSWorkspace.sessionDidBecomeActiveNotification) {
            var new = $0.state
            new.onConsole = true
            new.locked = Self.session().locked
            $0.state = new
        }
        on(.default, NSApplication.didChangeScreenParametersNotification) { $0.layout() }

        player.$track
            .map(Playback.init)
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.playbackChanged($0) }
            .store(in: &subscriptions)
    }

    func stop() {
        DistributedNotificationCenter.default().removeObserver(self)
        subscriptions.removeAll()
        musicEnd?.cancel()
        state = State()
    }

    private func on(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping (LockPlayer) -> Void) {
        center.publisher(for: name)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in if let self { action(self) } }
            .store(in: &subscriptions)
    }

    // MARK: State

    @objc private func locked() { state.locked = true }

    @objc private func unlocked() {
        var new = state
        new.locked = false
        new.screenSaver = false // to'xtash xabari yo'qolgan bo'lsa ham keyingi qulflashda pleyer chiqsin
        state = new
    }

    @objc private func saverStarted() { state.screenSaver = true }
    @objc private func saverStopped() { state.screenSaver = false }

    private func wake() {
        var new = state
        new.awake = true
        new.screenSaver = false
        state = new
    }

    private func playbackChanged(_ playback: Playback) {
        musicEnd?.cancel()
        musicEnd = nil
        if playback == .playing { state.music = true }
        // Allaqachon yashirin bo'lsa (ilova pauza paytida ochilgan), pauza uni chiqarmaydi.
        guard state.music, let grace = playback.grace else { return }
        let work = DispatchWorkItem { [weak self] in self?.state.music = false }
        musicEnd = work
        DispatchQueue.main.asyncAfter(deadline: .now() + grace, execute: work)
    }

    private static func session() -> (locked: Bool, onConsole: Bool) {
        let info = CGSessionCopyCurrentDictionary() as? [String: Any]
        return (info?["CGSSessionScreenIsLocked"] as? Bool ?? false, info?[kCGSessionOnConsoleKey as String] as? Bool ?? true)
    }

    // MARK: Window

    private func sync() { state.shows ? show() : hide() }

    private func show() {
        guard panel == nil else { return }
        let new = NSPanel(contentRect: NSRect(origin: .zero, size: LockCard.panelSize),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        new.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        new.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        new.isReleasedWhenClosed = false
        new.hidesOnDeactivate = false
        new.backgroundColor = .clear
        new.isOpaque = false
        new.hasShadow = false
        guard LockSpace.shared?.add(new) == true else {
            NSLog("NowBar: qulf ekrani qatlami tayyor bo'lmadi")
            return
        }
        Lyrics.shared.onLockScreen = true
        let host = HostingView(rootView: LockCard(player: player))
        host.sizingOptions = []
        new.contentView = host
        panel = new
        layout()
        new.orderFrontRegardless()
        NSLog("NowBar: qulf ekranida pleyer ko'rsatildi (oyna \(new.windowNumber))")

        // Tizim qulf holatini umuman bildirmasa, faqat ochilish xabariga tayanamiz.
        var seenLocked = false
        let timer = Timer(timeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            if Self.session().locked { seenLocked = true } else if seenLocked { self?.unlocked() }
        }
        timer.tolerance = Self.checkInterval / 5
        RunLoop.main.add(timer, forMode: .common)
        check = timer
    }

    private func hide() {
        check?.invalidate()
        check = nil
        guard let panel else { return }
        self.panel = nil
        Lyrics.shared.onLockScreen = false
        panel.orderOut(nil)
        panel.contentView = nil // progress va ekvalayzer to'xtaydi
        panel.close()
    }

    /// Parol maydoni asosiy (menyu satri bor) ekranda turadi, pleyer ham shu yerda. Karta soat bilan parol orasida.
    private func layout() {
        guard let panel, let screen = NSScreen.screens.first?.frame else { return }
        panel.setFrame(LockCard.frame(on: screen), display: true)
    }
}

/// Qulflangan ekrandagi karta: muqova, nom, progress va uchta tugma. Matn yoqilgan bo'lib, bu qo'shiqqa topilsa,
/// karta tepaga o'sib, hozirgi va keyingi qatorni ham ko'rsatadi. Boshqa hech narsa (xabar, modul) chiqmaydi.
struct LockCard: View {
    @ObservedObject var player: Player
    @ObservedObject private var lyrics = Lyrics.shared
    /// Progress surilayotgan joy (0...1).
    @State private var scrub: Double?
    @State private var shown = Equalizer.staticMode

    private static let pad: CGFloat = 20
    private static let cover: CGFloat = 60
    private static let rowGap: CGFloat = 16
    private static let controlGap: CGFloat = 12
    private static let control: CGFloat = 38
    /// Burchak radiusi = chekinish + muqova radiusi (konsentrik).
    private static let radius: CGFloat = pad + Island.coverRadius
    static let size = CGSize(width: Island.expandedWidth - 2 * Island.ear,
                             height: pad + cover + rowGap + Island.progressHeight + controlGap + control + pad - 6)
    /// Matn uzoqroqdan ham o'qilsin: island'dagidan kattaroq. Ikki qator hozirgisi, bitta keyingisi.
    private static let lyricsSize: CGFloat = 17
    private static let lyricsHeight: CGFloat = 72
    private static let lyricsGap: CGFloat = 12
    /// Soya kesilmasligi uchun oyna kartadan kattaroq.
    private static let shadow: CGFloat = 40
    static let panelSize = CGSize(width: size.width + 2 * shadow, height: size.height + lyricsGap + lyricsHeight + 2 * shadow)

    /// Pastda foydalanuvchi rasmi va parol, tepada soat: karta ekranning pastdan uchdan bir qismidan boshlanadi.
    static func frame(on screen: CGRect) -> CGRect {
        let bottom = max(screen.height * 0.32, 250)
        return CGRect(x: screen.midX - panelSize.width / 2, y: screen.minY + bottom - shadow,
                      width: panelSize.width, height: panelSize.height)
    }

    private var lines: [Lyrics.Line]? {
        guard lyrics.enabled, Lyrics.supports(player.display), case .found(let lines) = lyrics.state else { return nil }
        return lines
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        content
            .frame(width: Self.size.width,
                   height: Self.size.height + (lines == nil ? 0 : Self.lyricsGap + Self.lyricsHeight), alignment: .top)
            .background {
                ZStack {
                    Color.black
                    PlayerBackdrop(player: player)
                    LinearGradient(colors: [.black.opacity(0.45), .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 20, y: 8)
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 10)
            // Pastki cheti qimirlamaydi: matn chiqsa karta paroldan uzoqqa, tepaga o'sadi.
            .padding(.bottom, Self.shadow)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .animation(.spring(response: 0.42, dampingFraction: 0.86), value: lines == nil)
            .environment(\.colorScheme, .dark)
            .animation(.easeInOut(duration: 0.4), value: player.accent)
            .onAppear { withAnimation(.easeOut(duration: 0.35)) { shown = true } }
    }

    private var content: some View {
        let t = player.display
        return VStack(spacing: 0) {
            HStack(spacing: 14) {
                Cover(image: player.artwork, radius: Island.coverRadius)
                    .frame(width: Self.cover, height: Self.cover)
                    .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
                VStack(alignment: .leading, spacing: 3) {
                    Text(t.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(t.artist)
                        .font(.system(size: 13.5))
                        .foregroundStyle(.white.opacity(0.65))
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id(t.title)
                .transition(.opacity)
                Equalizer(playing: t.isPlaying, color: player.accent, height: 20)
                    .frame(width: Island.eqWidth, height: 20)
            }
            .frame(height: Self.cover)
            .animation(.easeInOut(duration: 0.3), value: t.title)

            Color.clear.frame(height: Self.rowGap)
            progress(t).frame(height: Island.progressHeight)
            Color.clear.frame(height: Self.controlGap)

            HStack(spacing: 34) {
                control("backward.fill", 21) { player.previous() }
                control(t.isPlaying ? "pause.fill" : "play.fill", 30) { player.togglePlay() }
                control("forward.fill", 21) { player.next() }
            }
            .frame(height: Self.control)
            if let lines {
                Color.clear.frame(height: Self.lyricsGap)
                LyricsLines(player: player, lines: lines, size: Self.lyricsSize)
                    .frame(height: Self.lyricsHeight)
                    .transition(.opacity)
            }
            Spacer(minLength: 0)
        }
        .padding([.horizontal, .top], Self.pad)
    }

    private func control(_ symbol: String, _ size: CGFloat, action: @escaping () -> Void) -> some View {
        IslandControl(symbol: symbol, size: size, area: CGSize(width: 48, height: Self.control), action: action)
    }

    /// Island'dagi progress kabi, lekin sekundiga bir marta yangilanadi: qulflangan Mac quvvatni tejaydi.
    private func progress(_ t: Track) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let duration = max(t.duration, 1)
            let position = scrub.map { $0 * duration } ?? player.position(at: ctx.date)
            HStack(spacing: 10) {
                Text(IslandView.time(position)).frame(width: 40, alignment: .leading)
                ProgressBar(fraction: position / duration, color: player.accent, onDrag: { scrub = $0 }) { f in
                    player.seek(to: f * duration)
                    scrub = nil
                }
                Text("-" + IslandView.time(duration - position)).frame(width: 44, alignment: .trailing)
            }
            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.6))
            // Jonli efirda davomiylik yo'q.
            .opacity(t.duration > 0 ? 1 : 0)
        }
    }
}

/// Qulflangan ekranda pleyer. Sahifasi yo'q. Qo'shiq nomi parolsiz ko'rinadi, shuning uchun sukut bo'yicha o'chiq.
final class LockModule: IslandModule {
    private let lock = LockPlayer(player: .shared)

    init() { super.init(id: "lock", symbol: "lock.fill", defaultOn: false) }

    override var title: String { L.lockScreen }
    override var summary: String {
        L.t("Mac qulflangan paytda ham musiqa boshqaruvi",
            "Управление музыкой, когда Mac заблокирован",
            "Music controls while the Mac is locked")
    }
    override var isAvailable: Bool { LockSpace.shared != nil }
    override func start() { lock.start() }
    override func stop() { lock.stop() }

    override var settings: AnyView? {
        AnyView(Text(L.lockScreenNote)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true))
    }
}

extension L {
    static var lockScreen: String { t("Qulf ekrani", "Экран блокировки", "Lock screen") }
    static var lockScreenNote: String {
        t("Musiqa ketayotganda pleyer qulflangan ekranda ham turadi. Qo'shiq nomi, muqovasi va (yoqilgan bo'lsa) matnini Mac'ni ochmasdan ko'rish mumkin.",
          "Пока играет музыка, плеер виден и на заблокированном экране. Название, обложку и текст (если включён) видно без разблокировки Mac.",
          "While music plays, the player also stays on the locked screen. Anyone near the Mac can see the title, artwork and, if turned on, the lyrics.")
    }
}
