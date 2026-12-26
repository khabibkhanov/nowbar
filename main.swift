import AppKit
import Combine
import ServiceManagement
import Sparkle
import SwiftUI

// MARK: - Model

struct Track: Equatable {
    var title = ""
    var artist = ""
    var duration = 0.0
    var isPlaying = false
    var bundleID = ""
    /// Pleyer xabar bermasa 0 (Spotify kabi), aks holda adapter raqamlari: 1 o'chiq, 2 albomlar/qo'shiq, 3 qo'shiqlar/pleylist.
    var shuffleMode = 0
    var repeatMode = 0
}

/// Tizimdagi istalgan pleyerning "Now Playing" ma'lumoti (Spotify, Yandex Music, YouTube, Apple Music...).
/// macOS 15.4+ da MediaRemote faqat Apple ilovalariga ochiq, shuning uchun mediaremote-adapter
/// /usr/bin/perl orqali ishga tushiriladi va JSON stream o'qiladi.
final class Player: ObservableObject {
    /// Ilovadagi yagona haqiqiy pleyer. Namunaviy holat (rasmlar, xush kelibsiz oynasi) uchun alohida nusxa yaratiladi.
    static let shared = Player()
    static let green = Color(red: 30 / 255, green: 215 / 255, blue: 96 / 255)
    private static let youtubeRed = Color(red: 1, green: 0, blue: 51 / 255)
    /// "Ilova rangi" rejimida taniqli pleyerlarning brend rangi. Ro'yxatda yo'q ilova uchun uning belgisidagi rang olinadi.
    private static let brandColors: [String: Color] = [
        "com.spotify.client": green,
        "com.apple.Music": Color(red: 250 / 255, green: 45 / 255, blue: 72 / 255),
    ]
    /// Brauzerlar: YouTube'ning muqovasi 16:9, boshqa saytlarniki odatda kvadrat. Shunga qarab YouTube qizili qo'yiladi.
    private static let browsers: Set<String> = [
        "com.apple.Safari", "com.google.Chrome", "com.brave.Browser", "company.thebrowser.Browser",
        "org.mozilla.firefox", "com.microsoft.edgemac", "com.operasoftware.Opera", "com.vivaldi.Vivaldi",
        "app.zen-browser.zen", "ru.yandex.desktop.yandex-browser",
    ]
    private static let albumColorKey = "useAlbumColor"
    private static let perl = URL(fileURLWithPath: "/usr/bin/perl")
    private static let script = Bundle.main.path(forResource: "mediaremote-adapter", ofType: "pl") ?? ""
    private static let framework = (Bundle.main.privateFrameworksPath ?? "") + "/MediaRemoteAdapter.framework"

    @Published private(set) var track = Track()
    /// Ekranda ko'rsatiladigan qo'shiq: qo'shiq almashganda keladigan bir lahzalik "bo'sh" holatni o'tkazib yuboradi.
    @Published private(set) var display = Track()
    @Published private(set) var artwork: NSImage?
    @Published private(set) var accent = Color.white

    private var albumAccent = Color.white
    private var iconAccents: [String: Color] = [:]
    private var info: [String: Any] = [:]
    private var stream: Process?
    private var buffer = Data()
    private var failures = 0
    private var pendingDisplay: DispatchWorkItem?
    private var artworkFallback: DispatchWorkItem?
    private static let switchGrace: TimeInterval = 1.5
    private var elapsed = 0.0
    private var elapsedAt = Date()
    /// Surilgandan keyin pleyer tasdiqlashini kutayotgan pozitsiya.
    private var pendingSeek: DispatchWorkItem?
    private static let seekGrace: TimeInterval = 3
    private static let seekTolerance = 2.0

    var useAlbumColor: Bool {
        get { UserDefaults.standard.object(forKey: Self.albumColorKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.albumColorKey); applyAccent() }
    }

    init() { applyAccent() }

    /// Xush kelibsiz oynasi va sayt rasmlari uchun namunaviy holat. Stream ishga tushirilmaydi.
    func showDemo() {
        let demo = Track(title: "Yulduzlar ostida", artist: "NowBar", duration: 214, isPlaying: true)
        track = demo
        display = demo
        elapsed = 83
        elapsedAt = Date()
        setArtwork(.demoArtwork)
    }

    // MARK: Stream

    /// Saytdan yuklangan ilova karantin belgisi bilan keladi. Foydalanuvchi NowBar'ga "Open Anyway" bilan ruxsat
    /// bergandan keyin ham ichidagi adapter framework karantinda qoladi va /usr/bin/perl uni yuklay olmaydi
    /// (Gatekeeper uni alohida bloklaydi). Shuning uchun faqat o'z bundle'imizdan belgini olib tashlaymiz.
    private static func clearOwnQuarantine() {
        let binary = framework + "/Versions/A/MediaRemoteAdapter"
        guard getxattr(binary, "com.apple.quarantine", nil, 0, 0, 0) >= 0 else { return }
        Installer.clearQuarantine(Bundle.main.bundleURL)
    }

    func start() {
        Self.clearOwnQuarantine()
        buffer.removeAll() // oldingi (yiqilgan) jarayondan qolgan chala qator yangisiga aralashmasin
        let process = Process()
        process.executableURL = Self.perl
        // micros: oddiy rejimda vaqt belgisi butun soniyagacha kesiladi va qo'shiq matni 1 soniyagacha oldinlab ketadi.
        // debounce: qo'shiq almashganda keladigan mayda yangilanishlar bittaga birlashadi.
        process.arguments = [Self.script, Self.framework, "stream", "--debounce=350", "--micros"]
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.consume(data) }
        }
        // Adapter yiqilsa qayta ishga tushadi. Tez-tez yiqilsa kutish 2 -> 4 -> ... -> 60 soniyagacha oshadi,
        // shunda adapter butunlay ishlamay qolsa ham CPU'ni band qilmaydi.
        let startedAt = Date()
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.failures = Date().timeIntervalSince(startedAt) < 10 ? self.failures + 1 : 0
                let delay = min(60, pow(2, Double(max(1, self.failures))))
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.start() }
            }
        }
        do {
            try process.run()
            stream = process
        } catch {
            NSLog("NowBar: adapter ishga tushmadi: \(error)")
        }
    }

    func stop() {
        stream?.terminationHandler = nil
        stream?.terminate()
    }

    /// Fikr bildirishdagi texnik ma'lumot uchun.
    var adapterStatus: String {
        stream?.isRunning == true ? "ishlayapti" : "ishlamayapti (\(failures) marta yiqildi)"
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = Data(buffer[buffer.startIndex..<newline])
            buffer = Data(buffer[buffer.index(after: newline)...])
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let payload = object["payload"] as? [String: Any] else { continue }

            if object["diff"] as? Bool == true {
                for (key, value) in payload {
                    if value is NSNull { info.removeValue(forKey: key) } else { info[key] = value }
                }
            } else {
                info = payload
            }
            apply(changed: Set(payload.keys))
        }
    }

    private func apply(changed: Set<String>) {
        let new = Track(
            title: info["title"] as? String ?? "",
            artist: info["artist"] as? String ?? "",
            duration: Self.seconds(info["durationMicros"]) ?? 0,
            isPlaying: info["playing"] as? Bool ?? false,
            bundleID: info["parentApplicationBundleIdentifier"] as? String ?? info["bundleIdentifier"] as? String ?? "",
            shuffleMode: info["shuffleMode"] as? Int ?? 0,
            repeatMode: info["repeatMode"] as? Int ?? 0
        )

        let wasEmpty = track.title.isEmpty
        if new != track { track = new }
        guard !new.title.isEmpty else { return }

        pendingDisplay?.cancel()
        pendingDisplay = nil
        // Qo'shiq/video almashganda macOS bir lahza boshqa, to'xtab turgan pleyerni (masalan, pauzadagi Spotify)
        // "hozir qo'yilgan" deb beradi. Ijro etayotgan pleyerdan shunga o'tishni biroz kutamiz:
        // asl pleyer davom etsa, bu lahza ekranda umuman ko'rinmaydi.
        if display.isPlaying, !new.isPlaying, new.bundleID != display.bundleID {
            let work = DispatchWorkItem { [weak self] in self?.commitDisplay(full: true) }
            pendingDisplay = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.switchGrace, execute: work)
            return
        }
        let timing = !changed.isDisjoint(with: ["elapsedTimeMicros", "timestampEpochMicros", "playing", "playbackRate"])
        let art = changed.contains("artworkData") || changed.contains("bundleIdentifier")
        commitDisplay(full: wasEmpty, timing: timing, art: art)
    }

    /// `info` dagi joriy holatni ekranga chiqaradi. `full` - hammasini qayta o'qish (bo'shliq yoki kechiktirilgan o'tishdan keyin).
    private func commitDisplay(full: Bool, timing: Bool = false, art: Bool = false) {
        pendingDisplay = nil
        if track.title != display.title || track.bundleID != display.bundleID { cancelPendingSeek() }
        if full || timing { updateTiming() }
        if track != display { display = track }
        if full || art { updateArtwork() }
    }

    /// Surilgandan keyin pleyer avval eski pozitsiyani yangi vaqt belgisi bilan yuboradi, to'g'risi ~0.5 soniyada keladi.
    /// Surilgan joyga mos kelmagan xabarni o'tkazib yuboramiz, aks holda progress orqaga sakrab qaytadi.
    private func updateTiming() {
        let newElapsed = Self.seconds(info["elapsedTimeMicros"]) ?? 0
        let newElapsedAt = Self.seconds(info["timestampEpochMicros"]).map(Date.init(timeIntervalSince1970:)) ?? Date()
        if pendingSeek != nil {
            let now = Date()
            let reported = newElapsed + (track.isPlaying ? max(0, now.timeIntervalSince(newElapsedAt)) : 0)
            guard abs(reported - position(at: now)) <= Self.seekTolerance else { return }
            cancelPendingSeek()
        }
        elapsed = newElapsed
        elapsedAt = newElapsedAt
        objectWillChange.send() // yopiq island'dagi matn qatori keyingi qator vaqtini shundan hisoblaydi
    }

    private static func seconds(_ micros: Any?) -> Double? { (micros as? Double).map { $0 / 1_000_000 } }

    private func cancelPendingSeek() {
        pendingSeek?.cancel()
        pendingSeek = nil
    }

    /// So'nggi ma'lum pozitsiyadan hozirgi vaqtgacha hisoblaydi, shunda progress silliq yuradi.
    func position(at date: Date) -> Double {
        let running = display.isPlaying ? date.timeIntervalSince(elapsedAt) : 0
        return min(max(display.duration, 0), elapsed + max(0, running))
    }

    // MARK: Artwork & color

    private func updateArtwork() {
        artworkFallback?.cancel()
        artworkFallback = nil
        let cover = (info["artworkData"] as? String)
            .flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
            .flatMap(NSImage.init(data:))
        if let cover { setArtwork(cover); return }

        // Brauzerlar yangi nomni muqovadan oldin yuboradi: muqova kelguncha eskisi turadi,
        // kelmasa (muqovasiz trek) pleyer ilovasining belgisi qo'yiladi.
        guard artwork != nil else { setArtwork(appIcon); return }
        let work = DispatchWorkItem { [weak self] in self?.setArtwork(self?.appIcon) }
        artworkFallback = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    private func setArtwork(_ image: NSImage?) {
        artwork = image
        albumAccent = image?.accentColor ?? .white
        applyAccent()
    }

    private var appURL: URL? {
        track.bundleID.isEmpty ? nil : NSWorkspace.shared.urlForApplication(withBundleIdentifier: track.bundleID)
    }

    private var appIcon: NSImage? { appURL.map { NSWorkspace.shared.icon(forFile: $0.path) } }

    private func applyAccent() {
        accent = useAlbumColor ? albumAccent : appAccent
    }

    /// Hozirgi pleyer ilovasining rangi: brend rangi, YouTube (brauzerda) yoki ilova belgisidagi jonli rang.
    /// Belgi kulrang bo'lsa yoki ilova noma'lum bo'lsa, yashil.
    private var appAccent: Color {
        let id = track.bundleID
        if Self.browsers.contains(id), let size = artwork?.size, size.width > size.height * 1.4 { return Self.youtubeRed }
        if let brand = Self.brandColors[id] { return brand }
        if id.isEmpty { return Self.green }
        if let cached = iconAccents[id] { return cached }
        let fromIcon = appIcon?.accentColor
        let color = (fromIcon == nil || fromIcon == .white) ? Self.green : fromIcon!
        iconAccents[id] = color
        return color
    }

    // MARK: Commands

    private func run(_ args: [String]) {
        let process = Process()
        process.executableURL = Self.perl
        process.arguments = [Self.script, Self.framework] + args
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    // MediaRemote buyruq raqamlari: 2 TogglePlayPause, 4 NextTrack, 5 PreviousTrack.
    func togglePlay() { run(["send", "2"]) }
    func next() { run(["send", "4"]) }
    func previous() { run(["send", "5"]) }

    /// Aralash: yoqilganda qo'shiqlar bo'yicha (3), o'chirilganda 1.
    func toggleShuffle() {
        setMode("shuffle", display.shuffleMode == 1 ? 3 : 1)
    }

    /// Takrorlash: o'chiq (1) -> pleylist (3) -> bitta qo'shiq (2) -> o'chiq.
    func cycleRepeat() {
        setMode("repeat", [1: 3, 3: 2][display.repeatMode] ?? 1)
    }

    /// Tugma darhol javob bersin: pleyer tasdig'ini kutmasdan holatni o'zimiz yangilaymiz.
    private func setMode(_ command: String, _ mode: Int) {
        run([command, String(mode)])
        info[command + "Mode"] = mode
        apply(changed: [command + "Mode"])
    }

    func seek(to seconds: Double) {
        run(["seek", String(Int(seconds * 1_000_000))])
        elapsed = seconds
        elapsedAt = Date()
        objectWillChange.send()

        // Pleyer surishni qo'llamasa (masalan, reklama paytida), kutish tugagach uning haqiqiy pozitsiyasiga qaytamiz.
        cancelPendingSeek()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingSeek = nil
            self.updateTiming()
            self.objectWillChange.send()
        }
        pendingSeek = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.seekGrace, execute: work)
    }

    func openApp() {
        guard let url = appURL else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }
}

extension NSImage {
    /// Namunaviy muqova (shom: quyosh va tepaliklar), kod bilan chizilgan.
    static let demoArtwork = NSImage(size: NSSize(width: 300, height: 300), flipped: false) { r in
        NSGradient(colors: [NSColor(red: 0.98, green: 0.36, blue: 0.45, alpha: 1),
                            NSColor(red: 1.0, green: 0.74, blue: 0.42, alpha: 1)])?.draw(in: r, angle: 90)
        NSColor(white: 1, alpha: 0.9).setFill()
        NSBezierPath(ovalIn: NSRect(x: 115, y: 120, width: 70, height: 70)).fill()
        for (i, color) in [NSColor(red: 0.55, green: 0.16, blue: 0.33, alpha: 0.85),
                           NSColor(red: 0.28, green: 0.07, blue: 0.22, alpha: 1)].enumerated() {
            let base = CGFloat(i) * 45
            let hills = NSBezierPath()
            hills.move(to: NSPoint(x: 0, y: 0))
            hills.line(to: NSPoint(x: 0, y: 120 - base))
            hills.curve(to: NSPoint(x: 300, y: 95 - base),
                        controlPoint1: NSPoint(x: 100, y: 175 - base), controlPoint2: NSPoint(x: 190, y: 40 - base))
            hills.line(to: NSPoint(x: 300, y: 0))
            hills.close()
            color.setFill()
            hills.fill()
        }
        return true
    }

    /// Muqovadagi eng jonli rang (to'yinganlik x yorqinlik bo'yicha), qora fonda ko'rinadigan qilib.
    /// Muqova kulrang/oq-qora bo'lsa, oq qaytadi.
    var accentColor: Color? {
        guard let cg = cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let side = 12
        var px = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }

        var best: (h: CGFloat, s: CGFloat, score: CGFloat) = (0, 0, -1)
        for i in stride(from: 0, to: px.count, by: 4) {
            let c = NSColor(red: CGFloat(px[i]) / 255, green: CGFloat(px[i + 1]) / 255,
                            blue: CGFloat(px[i + 2]) / 255, alpha: 1)
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            let score = s * b
            if b > 0.25, score > best.score { best = (h, s, score) }
        }
        guard best.score > 0.12 else { return .white }
        return Color(nsColor: NSColor(hue: best.h, saturation: min(max(best.s, 0.5), 0.85),
                                      brightness: 0.95, alpha: 1))
    }
}

// MARK: - Island state & layout

final class Island: ObservableObject {
    // Dizayn o'lchamlari. Hamma holatlar balandligi shulardan hisoblanadi - kontent hech qachon qirqilmaydi.
    static let ear: CGFloat = 6
    /// Yopiq holat: muqova/ekvalayzer yon qism o'rtasida, notch va tashqi chetdan bir xil masofada.
    static let coverSmall: CGFloat = 18
    static let wing: CGFloat = coverSmall + 2 * 5
    static let collapsedRadius: CGFloat = 12

    /// Notch yonida har tomonga oltitagacha belgi: hamma sahifa yoqilsa ham birortasi "Yana" ortida qolmaydi.
    static let expandedWidth: CGFloat = 520
    /// Burchak radiusi = ichki chekinish + muqova radiusi (konsentrik): 26 = 16 + 10.
    static let expandedRadius: CGFloat = 26
    static let inset: CGFloat = 16
    static let pad: CGFloat = ear + inset
    static let topGap: CGFloat = 8
    static let bottomGap: CGFloat = 14
    /// Barcha ikkinchi darajali tugmalar (⚙, orqaga, tanlov, amal) balandligi.
    static let control: CGFloat = 26
    static let coverBig: CGFloat = 48
    static let coverRadius: CGFloat = expandedRadius - inset
    static let eqWidth: CGFloat = 19.5
    static let eqSmallScale: CGFloat = 0.8

    // Pleyer: muqova qatori, rowGap, progress (yoki ovoz), 8, tugmalar.
    static let rowGap: CGFloat = 12
    static let progressHeight: CGFloat = 12
    static let expandedBody = topGap + coverBig + rowGap + progressHeight + 8 + control + bottomGap
    // Qo'shiq matni ochiq bo'lsa tugmalar ostiga qo'shiladi: lyricsGap, matn.
    static let lyricsGap: CGFloat = 8
    static let lyricsHeight: CGFloat = 54
    static let lyricsBody = lyricsGap + lyricsHeight
    /// Yopiq island ostidagi bitta matn qatori.
    static let lyricsLine: CGFloat = 20
    // Notch'siz ekran: yopiq holatda menyu satri ichida ixcham kapsula, ochiq holatda ekran chetidan uzilgan karta.
    /// Muqova va o'ng qanot orasi (notch o'rnida).
    static let floatingGap: CGFloat = 4
    /// Kartaning sahifa belgilari turadigan tepa qatori.
    static let floatingStrip: CGFloat = 30
    static let floatingTop: CGFloat = 6
    /// Kapsula ostidagi matn qatori kapsulaning o'ziga sig'maydi: u menyu satri ostida alohida turadi.
    static let floatingLyrics: CGFloat = 240
    /// Ko'rinmay turgan island'ni ochish uchun kursor ekran chetiga tegishi kerak: menyularga borayotganda ochilmasin.
    static let floatingEdge: CGFloat = 2
    // Sozlamalar: sarlavha, 10, qatorlar (orasi 6), matn izohi, 10, amallar.
    static let settingsRows: CGFloat = 3
    static let settingsNote: CGFloat = 14
    static let settingsBody = topGap + control + 10 + settingsRows * control + (settingsRows - 1) * 6 + settingsNote
        + 10 + control + bottomGap
    static let idleTile: CGFloat = 32
    static let idleBody = topGap + idleTile + bottomGap
    // Bosh sahifa: soat qatori, keyin har bir faol narsa (yoki "hech narsa") uchun homeGap va qator.
    static let homeClock: CGFloat = 40
    static let homeGap: CGFloat = 8
    static let homeRow: CGFloat = 42
    static func homeBody(rows: Int) -> CGFloat {
        topGap + homeClock + CGFloat(max(rows, 1)) * (homeGap + homeRow) + bottomGap
    }
    /// Bosh sahifaga sig'adigan qatorlar: qolganlari o'z sahifasida ko'rinadi.
    static let homeRows = 4
    // Notch yoniga sig'magan sahifalar uchun "Yana": hamma sahifalar katakchalarda.
    static let moreColumns = 4
    static let moreTile: CGFloat = 46
    static let moreGap: CGFloat = 6
    static func moreBody(pages: Int) -> CGFloat {
        let rows = CGFloat((pages + moreColumns - 1) / moreColumns)
        return topGap + rows * moreTile + (rows - 1) * moreGap + bottomGap
    }
    static let maxBody = max(expandedBody + lyricsBody, settingsBody, homeBody(rows: homeRows),
                             topGap + AgentsModule.maxHeight + bottomGap)

    enum Page: Hashable {
        case home, player, module(String), settings, more, notice

        /// Sozlamada saqlanadigan nom (tezkor tugma sahifasi).
        var key: String {
            if case .module(let id) = self { return id }
            return self == .home ? "home" : self == .player ? Modules.player : ""
        }
    }

    /// Island ochilganda qaysi sahifa chiqadi. Javob kutayotgan narsa birinchi. Bitta narsa faol bo'lsa o'zining
    /// sahifasi, bir nechtasi bo'lsa hammasi ko'rinadigan bosh sahifa.
    static func opening(playing: Bool, hasTrack: Bool, active: [(page: Page, level: Activity.Level)]) -> Page {
        if let first = active.first, first.level == .waiting { return first.page }
        switch (active.count, playing) {
        case (0, _): return hasTrack ? .player : .home
        case (1, false): return active[0].page
        default: return .home
        }
    }

    let modules: Modules
    private var modulesChange: AnyCancellable?

    init(modules: Modules = .shared) {
        self.modules = modules
        modulesChange = modules.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    @Published var expanded = false
    @Published var visible = false
    /// Hozir biror narsa qo'yilganmi. Yo'q bo'lsa island faqat hover'da "bo'sh" holatda ochiladi (sozlamalar uchun).
    @Published var hasTrack = false
    @Published var page = Page.player
    /// Pleyer ostida qo'shiq matni ochiq (AppDelegate boshqaradi: faqat hover'da, qisqa ochilishlarda emas).
    @Published var showsLyrics = false
    /// Yopiq island ostida hozirgi matn qatori turadi (AppDelegate boshqaradi).
    @Published var showsLyricsLine = false
    @Published var notch = CGSize(width: 190, height: 32)
    /// Notch'siz ekranda menyu satri balandligi, nil - haqiqiy notch bor.
    @Published var menuBar: CGFloat?
    var floating: Bool { menuBar != nil }
    /// Chiqish qurilmasi menyusi ochiq: kursor island'dan chiqsa ham yopilmasin.
    @Published var holding = false
    /// Oshganda pleyer sahifasida progress o'rnida ovoz qatori ochiladi (scroll, klaviatura tugmalari).
    @Published var volumeNudge = 0

    /// Sozlamalar sahifasidagi amallar (AppDelegate ulaydi).
    var checkForUpdates: () -> Void = {}
    /// Yangilanish fonda o'zi yuklansinmi (Sparkle automaticallyDownloadsUpdates). O'rnatishdan oldin baribir so'raladi.
    @Published var autoUpdate = true
    private static let hideInFullScreenKey = "hideInFullScreen"
    /// To'liq ekrandagi ilova (film, o'yin, taqdimot) ustida island ko'rinmasin.
    @Published var hideInFullScreen = UserDefaults.standard.object(forKey: hideInFullScreenKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(hideInFullScreen, forKey: Self.hideInFullScreenKey) }
    }
    private static let displayKey = "display"
    /// Island turadigan ekran.
    @Published var display = UserDefaults.standard.string(forKey: displayKey).flatMap(DisplayChoice.init) ?? .automatic {
        didSet { UserDefaults.standard.set(display.rawValue, forKey: Self.displayKey) }
    }
    /// `.notice` sahifasidagi xabar.
    @Published var notice: Notice?
    /// Notch yonidagi sahifalar, chapdan o'ngga. Sozlamalar doim oxirida, oradagilar tartibini foydalanuvchi tanlaydi.
    var pages: [Page] { [.home] + modules.orderedPages + [.settings] }

    /// Yon sahifaga o'tish (ikki barmoq bilan surish). Chetda to'xtaydi.
    func turnPage(_ step: Int) {
        guard let index = page == .more ? moreIndex(step) : pages.firstIndex(of: page), pages.indices.contains(index + step) else { return }
        page = pages[index + step]
    }

    /// Bosh sahifadagi qatorlar soni.
    var activeCount: Int { min((hasTrack ? 1 : 0) + modules.active.count, Self.homeRows) }
    /// Bosh sahifadagi oxirgi qator. Faol narsalar joyni to'ldirsa chiqmaydi: ular muhimroq.
    var glance: (module: IslandModule, view: AnyView)? { activeCount < Self.homeRows ? modules.glance : nil }

    var showGuide: () -> Void = {}
    var showFeedback: () -> Void = {}
    var showSettings: () -> Void = {}

    /// Ekranga mos o'lchamlar: notch'ning o'zi yoki kapsula va karta.
    func fit(_ display: Display) {
        notch = display.notch ?? CGSize(width: Self.floatingGap, height: Self.floatingStrip)
        menuBar = display.notch == nil ? display.menuBar : nil
    }

    /// Yopiq island'ning matn qatorisiz balandligi. Kapsula menyu satridan har tomonda 1 pt kichik.
    var barHeight: CGFloat { menuBar.map { min(max($0 - 2, 20), 24) } ?? notch.height }
    /// Ochiq island'da mazmundan yuqoridagi joy. Xabarda sahifa belgilari yo'q: notch bo'lmasa bo'sh qator qolmaydi.
    var strip: CGFloat { floating && page == .notice ? Self.bottomGap - Self.topGap : notch.height }
    /// Ekranning yuqori chetigacha bo'sh joy. Notch'li ekranda island chetga yopishgan.
    var topInset: CGFloat { menuBar.map { expanded ? Self.floatingTop : max(($0 - barHeight) / 2, 1) } ?? 0 }
    /// Kapsulada muqova va qanot biroz kichik.
    var wingScale: CGFloat { floating ? (barHeight - 6) / Self.coverSmall : 1 }

    var collapsedSize: CGSize {
        CGSize(width: notch.width + 2 * (Self.wing + Self.ear),
               height: barHeight + (showsLyricsLine && !floating ? Self.lyricsLine : 0))
    }

    var expandedSize: CGSize {
        let player = Self.expandedBody + (showsLyrics ? Self.lyricsBody : 0)
        let body: CGFloat
        switch page {
        case .home: body = Self.homeBody(rows: max(activeCount, 1) + (glance == nil ? 0 : 1))
        case .settings: body = Self.settingsBody
        case .more: body = Self.moreBody(pages: pages.count)
        case .module(let id): body = Self.topGap + (modules[id]?.pageHeight ?? 0) + Self.bottomGap
        case .notice: body = Self.idleBody
        case .player: body = hasTrack ? player : Self.idleBody
        }
        return CGSize(width: Self.expandedWidth, height: strip + body)
    }

    var currentSize: CGSize { expanded ? expandedSize : collapsedSize }
    /// Kursor shu joyda bo'lsa island ochiladi (yoki ochiq qoladi). Matn qatori kirmaydi: u ilova oynasi ustida
    /// turadi, ostidagi tablarga borayotgan kursor island'ni ochib yubormasin.
    /// Balandlik ekranning yuqori chetidan hisoblanadi.
    var hoverSize: CGSize {
        if expanded { return CGSize(width: expandedSize.width, height: expandedSize.height + topInset) }
        return CGSize(width: collapsedSize.width, height: menuBar.map { visible ? $0 : Self.floatingEdge } ?? notch.height)
    }

    /// Muqova va nom qatorining markazi (kengaygan holat).
    var rowCenterY: CGFloat { notch.height + Self.topGap + Self.coverBig / 2 }

    /// Notch (kamera) chetlari island koordinatalarida (yopiq holat).
    var notchLeftX: CGFloat { Self.ear + Self.wing }
    var notchRightX: CGFloat { collapsedSize.width - Self.ear - Self.wing }
}

// MARK: - Shapes and small views

/// Yuqorisi ekran chetiga yopishgan, tepa burchaklari ichkariga egilgan notch shakli.
struct NotchShape: Shape {
    var ear: CGFloat
    var bottom: CGFloat
    /// Notch'siz ekran: chetga yopishmagan, to'rttala burchagi bir xil. Eni quloqlarsiz, mazmun joyi o'zgarmaydi.
    var floating = false

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(ear, bottom) }
        set { ear = newValue.first; bottom = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        if floating {
            let r = r.insetBy(dx: ear, dy: 0), radius = min(bottom, r.width / 2, r.height / 2)
            return Path(roundedRect: r, cornerRadius: max(radius, 0))
        }
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + ear, y: r.minY + ear), control: CGPoint(x: r.minX + ear, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + ear, y: r.maxY - bottom))
        p.addQuadCurve(to: CGPoint(x: r.minX + ear + bottom, y: r.maxY), control: CGPoint(x: r.minX + ear, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - ear - bottom, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - ear, y: r.maxY - bottom), control: CGPoint(x: r.maxX - ear, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - ear, y: r.minY + ear))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - ear, y: r.minY))
        p.closeSubpath()
        return p
    }
}

struct Equalizer: View {
    var playing: Bool
    var color: Color
    var height: CGFloat
    /// ImageRenderer NSView'ni chiza olmaydi: sayt rasmlari uchun statik ustunlar chiziladi.
    static var staticMode = false

    var body: some View {
        if Self.staticMode {
            HStack(spacing: 2.5) {
                ForEach(Array([0.55, 1.0, 0.4, 0.8].enumerated()), id: \.offset) { _, level in
                    Capsule()
                        .fill(LinearGradient(colors: [color, color.opacity(0.55)], startPoint: .top, endPoint: .bottom))
                        .frame(width: 3, height: height * level)
                }
            }
            .frame(height: height)
        } else {
            EqualizerLayer(playing: playing, color: color)
        }
    }
}

/// Ekvalayzer Core Animation'da: animatsiyani render server bajaradi, ilova CPU'si deyarli sarflanmaydi.
/// (SwiftUI TimelineView bilan doimiy ~8% CPU ketardi.)
struct EqualizerLayer: NSViewRepresentable {
    var playing: Bool
    var color: Color

    func makeNSView(context: Context) -> EqualizerView { EqualizerView() }

    func updateNSView(_ view: EqualizerView, context: Context) {
        view.update(playing: playing, color: NSColor(color))
    }
}

final class EqualizerView: NSView {
    private static let barWidth: CGFloat = 3
    private static let spacing: CGFloat = 2.5
    private static let durations: [CFTimeInterval] = [0.42, 0.58, 0.36, 0.5]
    private static let idleScale: CGFloat = 0.18

    private var bars: [CAGradientLayer] = []
    private var playing: Bool?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        for _ in Self.durations.indices {
            let bar = CAGradientLayer()
            bar.cornerRadius = Self.barWidth / 2
            // macOS'da layer koordinatasi pastdan yuqoriga: to'liq rang tepada bo'lishi uchun.
            bar.startPoint = CGPoint(x: 0.5, y: 1)
            bar.endPoint = CGPoint(x: 0.5, y: 0)
            bar.transform = CATransform3DMakeScale(1, Self.idleScale, 1)
            layer?.addSublayer(bar)
            bars.append(bar)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            // transform ni vaqtincha olib, haqiqiy o'lchamni qo'yamiz; markaz atrofida masshtablanadi.
            let transform = bar.transform
            bar.transform = CATransform3DIdentity
            bar.frame = CGRect(x: CGFloat(i) * (Self.barWidth + Self.spacing), y: 0,
                               width: Self.barWidth, height: bounds.height)
            bar.transform = transform
        }
        CATransaction.commit()
    }

    func update(playing: Bool, color: NSColor) {
        let colors = [color.cgColor, color.withAlphaComponent(0.55).cgColor]
        for bar in bars where bar.colors as? [CGColor] != colors { bar.colors = colors }

        guard playing != self.playing else { return }
        self.playing = playing
        for (i, bar) in bars.enumerated() {
            bar.removeAnimation(forKey: "eq")
            guard playing else {
                bar.transform = CATransform3DMakeScale(1, Self.idleScale, 1)
                continue
            }
            let anim = CABasicAnimation(keyPath: "transform.scale.y")
            anim.fromValue = 0.3
            anim.toValue = 1.0
            anim.duration = Self.durations[i]
            anim.autoreverses = true
            anim.repeatCount = .infinity
            anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            anim.timeOffset = Double(i) * 0.17
            bar.add(anim, forKey: "eq")
        }
    }
}

struct Cover: View {
    var image: NSImage?
    var radius: CGFloat

    var body: some View {
        Group {
            if let image {
                // Color.clear berilgan freymni saqlaydi; 16:9 video rasmlari kvadratga qirqiladi.
                Color.clear.overlay(Image(nsImage: image).resizable().aspectRatio(contentMode: .fill))
            } else {
                ZStack {
                    Color.white.opacity(0.12)
                    Image(systemName: "music.note").foregroundStyle(.white.opacity(0.6))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

/// Bosib yoki surib boshqariladigan yo'lak: qo'shiq progressi va ovoz balandligi.
struct ProgressBar: View {
    var fraction: Double
    var color: Color
    /// Surish davomida har bir o'zgarishda (ovoz shu zahoti o'zgaradi). Surish tugasa yoki uzilsa nil keladi.
    var onDrag: (Double?) -> Void = { _ in }
    /// Qo'yib yuborilganda bir marta (seek: pleyerlar uzluksiz surishni qo'llamaydi).
    var onEnd: (Double) -> Void = { _ in }
    /// Qiymat sakrab o'zgarsa (ovoz), yo'lak unga silliq yetib boradi. Progress har 0.25 s'da yangilanadi, unga kerak emas.
    var smooth = false
    @State private var hovering = false
    /// Surilayotgan joy: pleyer javobini kutmay, yo'lak barmoq ortidan yuradi.
    /// GestureState: surish uzilsa ham (island yopilsa) o'zi tozalanadi, aks holda progress qotib qolardi.
    @GestureState private var dragged: Double?

    var body: some View {
        GeometryReader { g in
            let active = hovering || dragged != nil
            let fraction = { (x: CGFloat) in Double(min(max(x / max(g.size.width, 1), 0), 1)) }
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.18))
                Capsule()
                    .fill(LinearGradient(colors: [color.opacity(0.55), color], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(0, g.size.width * min(max(dragged ?? self.fraction, 0), 1)))
                    // Tashqaridan kelgan o'zgarish (klaviaturadagi ovoz tugmalari) sakramasdan suriladi.
                    .animation(smooth && dragged == nil ? .easeOut(duration: 0.18) : nil, value: self.fraction)
                    .shadow(color: color.opacity(0.6), radius: active ? 6 : 3)
            }
            .frame(height: active ? 7 : 4)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($dragged) { v, state, _ in state = fraction(v.location.x) }
                    .onEnded { v in onEnd(fraction(v.location.x)) }
            )
            .onChange(of: dragged) { _, f in onDrag(f) }
            .animation(.easeOut(duration: 0.15), value: active)
        }
        .frame(height: 12)
        .onHover { h in hovering = h }
    }
}

// MARK: - Island view

struct IslandView: View {
    @ObservedObject var player: Player
    @ObservedObject var island: Island
    @ObservedObject private var language = Language.shared // til almashsa matnlar darhol yangilanadi
    @ObservedObject private var lyrics = Lyrics.shared
    /// Progress surilayotgan joy (0...1): vaqt yozuvlari shunga qarab ko'rsatiladi.
    @State private var scrub: Double?
    /// 🔊 bosilganda progress qatori o'rnida ovoz qatori turadi (bir vaqtda bitta yo'lak).
    @State private var showVolume = false
    /// Ovoz qatori bilan har ishlaganda oshadi: tinch qolsa bir necha soniyadan keyin progress qaytadi.
    @State private var volumeTouch = 0
    private static let rowSwap = Animation.spring(response: 0.35, dampingFraction: 0.85)

    private static let morph = Animation.spring(response: 0.42, dampingFraction: 0.82)
    // Matn shakl kattalashgach chiqadi, yig'ilishda esa darhol yo'qoladi: harflar shakldan tashqarida qolmaydi.
    private static let contentTransition = AnyTransition.asymmetric(
        insertion: .opacity.combined(with: .offset(y: -6)).animation(.easeOut(duration: 0.22).delay(0.14)),
        removal: .opacity.animation(.easeIn(duration: 0.08))
    )

    var body: some View {
        let size = island.currentSize
        let shape = NotchShape(ear: Island.ear, bottom: island.expanded ? Island.expandedRadius : Island.collapsedRadius,
                               floating: island.floating)

        ZStack(alignment: .topLeading) {
            shape
                .fill(.black)
                .overlay(background.clipShape(shape).opacity(island.expanded ? 1 : 0))
                // Kapsula qora menyu satrida ham ko'rinsin: notch'dagidan farqli, uning chegarasi bor.
                .overlay(shape.stroke(.white.opacity(island.floating ? 0.14 : island.expanded ? 0.08 : 0), lineWidth: 1))
                .shadow(color: .black.opacity(island.expanded ? 0.5 : 0), radius: 18, y: 10)

            ZStack(alignment: .topLeading) {
                if island.expanded {
                    Group {
                        if island.page == .home {
                            HomePage(player: player, island: island)
                        } else if island.page == .settings {
                            IslandSettings(player: player, island: island)
                        } else if island.page == .more {
                            MorePage(island: island)
                        } else if case .module(let id) = island.page, let module = island.modules[id] {
                            modulePage(module)
                        } else if island.page == .notice, let notice = island.notice {
                            noticeContent(notice)
                        } else if island.hasTrack {
                            expandedContent
                        } else {
                            idleContent
                        }
                    }
                    .transition(Self.contentTransition)
                    if island.page != .notice {
                        PageStrip(island: island, accent: player.accent).transition(Self.contentTransition)
                    }
                }
                // Muqova va ekvalayzer faqat pleyer sahifasida, qo'shiq bor paytda.
                let showArt = island.hasTrack && island.page == .player
                cover(in: size).opacity(showArt ? 1 : 0)
                let active = island.expanded ? nil : island.modules.active.first
                equalizer(in: size).opacity(showArt && active == nil ? 1 : 0)
                if let active { wings(active, hasCover: showArt).transition(.opacity) }
                if island.showsLyricsLine, !island.expanded, !island.floating {
                    LyricsLine(player: player, width: size.width - 2 * (Island.ear + Island.collapsedRadius))
                        .position(x: size.width / 2, y: island.notch.height + Island.lyricsLine / 2 - 2)
                        .transition(Self.contentTransition)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipShape(shape)
        }
        .frame(width: size.width, height: size.height)
        .overlay(alignment: .top) {
            if island.floating, island.showsLyricsLine, !island.expanded { floatingLyrics.transition(Self.contentTransition) }
        }
        .padding(.top, island.topInset)
        .opacity(island.visible ? 1 : 0)
        .scaleEffect(island.visible ? 1 : 0.6, anchor: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(Self.morph, value: island.expanded)
        .animation(Self.morph, value: island.page)
        .animation(Self.morph, value: island.hasTrack)
        .animation(Self.morph, value: island.showsLyrics)
        .animation(Self.morph, value: island.showsLyricsLine)
        .animation(Self.morph, value: size)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: island.visible)
        .animation(.easeInOut(duration: 0.4), value: player.accent)
        .onChange(of: island.expanded) { _, expanded in
            if !expanded { showVolume = false; scrub = nil }
        }
        // Progress surilayotganda qator almashsa, surish oxiri kelmaydi: qolib ketgan joy progressni qotirmasin.
        .onChange(of: showVolume) { scrub = nil }
        .onChange(of: island.volumeNudge) {
            if !showVolume { withAnimation(Self.rowSwap) { showVolume = true } }
            volumeTouch += 1
        }
    }

    /// Notch'siz ekranda matn qatori: kapsuladan pastda, menyu satridan tashqarida.
    private var floatingLyrics: some View {
        LyricsLine(player: player, width: Island.floatingLyrics - 2 * Island.collapsedRadius)
            .frame(width: Island.floatingLyrics)
            .background(.black, in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.14), lineWidth: 1))
            .offset(y: island.barHeight + 4)
    }

    // Muqova ikkala holatda ham bitta element: joyi va o'lchami animatsiya bilan o'zgaradi.
    private func cover(in size: CGSize) -> some View {
        let big = island.expanded
        let side = big ? Island.coverBig : Island.coverSmall * island.wingScale
        let center = big
            ? CGPoint(x: Island.pad + Island.coverBig / 2, y: island.rowCenterY)
            : CGPoint(x: Island.ear + Island.wing / 2, y: island.barHeight / 2) // yon qism o'rtasi
        return Cover(image: player.artwork, radius: big ? Island.coverRadius : 5)
            .frame(width: side, height: side)
            .shadow(color: player.accent.opacity(big ? 0.4 : 0), radius: 10)
            .position(center)
            .onTapGesture { player.openApp() }
    }

    private func equalizer(in size: CGSize) -> some View {
        let big = island.expanded
        let scale: CGFloat = big ? 1 : Island.eqSmallScale * island.wingScale
        let center = big
            ? CGPoint(x: size.width - Island.pad - Island.eqWidth / 2, y: island.rowCenterY)
            : CGPoint(x: island.notchRightX + Island.wing / 2, y: island.barHeight / 2) // yon qism o'rtasi
        return Equalizer(playing: player.display.isPlaying, color: player.accent, height: 20)
            .frame(width: Island.eqWidth, height: 20)
            .scaleEffect(scale)
            .position(center)
    }

    /// Yopiq island'da eng muhim faol modul: o'ngda uning belgisi, musiqa bo'lmasa chapda modul ikonkasi.
    private func wings(_ active: (module: IslandModule, activity: Activity), hasCover: Bool) -> some View {
        ZStack {
            if !hasCover {
                Image(systemName: active.module.symbol)
                    .font(.system(size: 13 * island.wingScale, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .position(x: Island.ear + Island.wing / 2, y: island.barHeight / 2)
            }
            active.activity.wing
                .scaleEffect(island.wingScale)
                .position(x: island.notchRightX + Island.wing / 2, y: island.barHeight / 2)
        }
        .allowsHitTesting(false)
    }

    private func modulePage(_ module: IslandModule) -> some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: island.notch.height + Island.topGap)
            module.page(accent: player.accent).frame(height: module.pageHeight)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Island.pad)
        .frame(width: island.expandedSize.width, height: island.expandedSize.height)
    }

    /// Kengaygan holat foni: xiralashtirilgan muqova (Apple Music uslubi) yoki yashil nur.
    /// Tepasi qora qoladi, shunda notch bilan qo'shilib ketadi.
    private var background: some View {
        ZStack {
            PlayerBackdrop(player: player)
            // Notch balandligigacha to'liq qora: kamera atrofida rang ko'rinmasligi uchun.
            let notchEnd = island.strip / island.expandedSize.height
            LinearGradient(stops: [.init(color: .black, location: 0),
                                   .init(color: .black, location: notchEnd),
                                   .init(color: .black.opacity(0.55), location: notchEnd + 0.22),
                                   .init(color: .black.opacity(0.3), location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
    }

    // Balandliklar Island.expandedBody formulasiga 1:1 mos: notch, topGap, muqova qatori, 14, progress (yoki ovoz), 10, tugmalar, bottomGap.
    private var expandedContent: some View {
        let t = player.display
        return VStack(spacing: 0) {
            Color.clear.frame(height: island.notch.height + Island.topGap)

            HStack(spacing: 12) {
                // Muqova va ekvalayzer alohida chiziladi, bu yerda faqat joy band qilinadi.
                Color.clear.frame(width: Island.coverBig, height: Island.coverBig)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(t.artist)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.6))
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                // Yangi qo'shiq nomi eski ustiga yumshoq almashinadi (island yopilib-ochilmaydi).
                .id(t.title)
                .transition(.opacity.combined(with: .offset(y: 4)))
                Color.clear.frame(width: Island.eqWidth, height: 20)
            }
            .frame(height: Island.coverBig)
            .animation(.easeInOut(duration: 0.3), value: t.title)

            Color.clear.frame(height: Island.rowGap)

            ZStack {
                if showVolume {
                    VolumeRow(island: island, accent: player.accent) { volumeTouch += 1 }
                        .transition(.blurReplace)
                } else {
                    progressRow(t).transition(.blurReplace)
                }
            }
            .frame(height: Island.progressHeight)
            .task(id: volumeTouch) {
                guard showVolume else { return }
                // Slayder bosib turilgan bo'lsa (kursor qimirlamasa ham) yopilmaydi.
                repeat { try? await Task.sleep(for: .seconds(3)) } while !Task.isCancelled && NSEvent.pressedMouseButtons & 1 != 0
                guard !Task.isCancelled else { return }
                withAnimation(Self.rowSwap) { showVolume = false }
            }

            Color.clear.frame(height: 8)

            ZStack {
                // O'yin tugmalari aniq o'rtada: matn chap chetda, 🔊 o'ng chetda (simmetriya).
                // Aralash va takrorlash faqat pleyer ularni bildirsa (Apple Music); Spotify bermaydi.
                // Beshta tugma va matn tugmasi birga chiqsa oraliq torayadi: chetdagi tugmaga joy qolsin.
                HStack(spacing: t.shuffleMode != 0 || t.repeatMode != 0 ? (lyrics.enabled ? 16 : 20) : 30) {
                    if t.shuffleMode != 0 {
                        mode("shuffle", on: t.shuffleMode != 1, help: L.shuffle) { player.toggleShuffle() }
                    }
                    IslandControl(symbol: "backward.fill", size: 15) { player.previous() }
                    IslandControl(symbol: t.isPlaying ? "pause.fill" : "play.fill", size: 21) { player.togglePlay() }
                    IslandControl(symbol: "forward.fill", size: 15) { player.next() }
                    if t.repeatMode != 0 {
                        mode(t.repeatMode == 2 ? "repeat.1" : "repeat", on: t.repeatMode != 1, help: L.repeatMode) {
                            player.cycleRepeat()
                        }
                    }
                }
                HStack {
                    if lyrics.enabled, Lyrics.supports(t) {
                        IslandIconButton(symbol: "quote.bubble.fill", help: L.lyrics,
                                         highlight: lyrics.open ? player.accent : nil) { lyrics.toggleOpen() }
                    }
                    Spacer()
                    VolumeButton(active: showVolume, accent: player.accent) {
                        withAnimation(Self.rowSwap) { showVolume.toggle() }
                        volumeTouch += 1
                    }
                }
            }
            .frame(height: Island.control)

            if island.showsLyrics {
                Color.clear.frame(height: Island.lyricsGap)
                LyricsSection(player: player).transition(Self.contentTransition)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, Island.pad)
        .frame(width: island.expandedSize.width, height: island.expandedSize.height)
    }

    private func progressRow(_ t: Track) -> some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
            let dur = max(t.duration, 1)
            let pos = scrub.map { $0 * dur } ?? player.position(at: ctx.date)
            HStack(spacing: 10) {
                Text(Self.time(pos)).frame(width: 30, alignment: .leading)
                ProgressBar(fraction: pos / dur, color: player.accent, onDrag: { scrub = $0 }) { f in
                    player.seek(to: f * dur)
                    scrub = nil
                }
                Text("-" + Self.time(dur - pos)).frame(width: 34, alignment: .trailing)
            }
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.55))
            // Jonli efirda (radio, YouTube live) davomiylik 0 bo'ladi: progress ma'nosiz, yashiriladi.
            .opacity(t.duration > 0 ? 1 : 0)
        }
    }

    /// Musiqa sahifasi, hech narsa qo'yilmaganda (faqat hover'da ko'rinadi).
    private var idleContent: some View {
        messageRow("music.note", .white.opacity(0.7), L.nothingPlaying, L.playSomething) { EmptyView() }
    }

    /// Modul yuborgan xabar: bir necha soniyaga ochiladi.
    private func noticeContent(_ notice: Notice) -> some View {
        messageRow(notice.symbol, notice.tint, notice.title, notice.text) { EmptyView() }
    }

    /// Bir qatorli holat: belgi, sarlavha, izoh va o'ngda tugmalar.
    private func messageRow<Trailing: View>(_ symbol: String, _ tint: Color, _ title: String, _ text: String,
                                            @ViewBuilder trailing: () -> Trailing) -> some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: island.strip + Island.topGap)
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: Island.idleTile, height: Island.idleTile)
                    .background(.white.opacity(0.08),
                                in: RoundedRectangle(cornerRadius: Island.coverRadius - 2, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(text)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.5))
                }
                .lineLimit(1)
                Spacer()
                trailing()
            }
            .frame(height: Island.idleTile)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Island.pad)
        .frame(width: island.expandedSize.width, height: island.expandedSize.height)
    }

    /// Aralash / takrorlash: o'yin tugmalari yonida kichik belgi, yoqilganda aksent rangda.
    private func mode(_ symbol: String, on: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(on ? player.accent : .white.opacity(0.45))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 22, height: Island.control)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help(help)
        .animation(.easeOut(duration: 0.2), value: on)
    }

    static func time(_ s: Double) -> String {
        let v = Int(max(0, s))
        return String(format: "%d:%02d", v / 60, v % 60)
    }
}

/// Xiralashtirilgan muqova yoki aksent rangidagi nur: island va qulf ekranidagi karta foni.
struct PlayerBackdrop: View {
    @ObservedObject var player: Player

    var body: some View {
        if player.useAlbumColor, let image = player.artwork {
            // Color.clear o'lchamni island bilan cheklaydi: aks holda "fill" rasm freymni kattalashtirib yuboradi.
            Color.clear.overlay(
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .scaleEffect(1.5)
                    .blur(radius: 38)
                    .saturation(1.5)
            )
            .clipped()
        } else {
            RadialGradient(colors: [player.accent.opacity(0.5), .clear],
                           center: .bottomLeading, startRadius: 10, endRadius: 380)
        }
    }
}

/// O'rtadagi boshqaruv tugmasi (pleyer va taymer).
struct IslandControl: View {
    let symbol: String
    let size: CGFloat
    /// Bosiladigan joy.
    var area = CGSize(width: 30, height: Island.control)
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size))
                .foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: area.width, height: area.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

/// ⚙ ga simmetrik 🔊 tugmasi: belgisi ovoz darajasini ko'rsatadi, ovoz qatori ochiq bo'lsa aksent rangda.
struct VolumeButton: View {
    var active: Bool
    var accent: Color
    var action: () -> Void
    @ObservedObject private var audio = AudioOutput.shared

    var body: some View {
        IslandIconButton(symbol: audio.symbol, help: L.volume, highlight: active ? accent : nil, action: action)
    }
}

/// Ovoz qatori progress qatori o'rnida, u bilan bir xil o'lchamda: chapda ovozsiz tugmasi, o'rtada slayder,
/// o'ngda qurilma tanlash. Qurilma ovozini Mac boshqara olmasa (HDMI), slayder o'rnida qurilma nomi turadi.
struct VolumeRow: View {
    @ObservedObject var island: Island
    var accent: Color
    /// Har bir harakatda: ovoz qatori ochiq turish vaqti yangidan boshlanadi.
    var onInteract: () -> Void
    @ObservedObject private var audio = AudioOutput.shared

    var body: some View {
        HStack(spacing: 10) {
            Button { audio.setMuted(!audio.muted); onInteract() } label: {
                Image(systemName: audio.symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 30, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .disabled(!audio.canMute)
            .help(L.mute)

            if audio.canSetVolume {
                // Oq rangda: rangli progress bilan adashtirilmasin.
                ProgressBar(fraction: audio.muted ? 0 : Double(audio.volume), color: .white,
                            onDrag: { f in
                                guard let f else { return }
                                audio.setVolume(Float(f))
                                onInteract()
                            }, smooth: true)
            } else {
                Text(audio.devices.first { $0.id == audio.current }?.name ?? "")
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button(action: chooseDevice) {
                Image(systemName: "airplayaudio")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 34, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .help(L.output)
        }
        .foregroundStyle(.white.opacity(0.55))
    }

    /// Tizim menyusi kursor yonida ochiladi. popUp menyu yopilguncha qaytmaydi: shu vaqt island ochiq turadi.
    private func chooseDevice() {
        let menu = NSMenu()
        let actions = audio.devices.map { device in MenuAction { audio.select(device.id) } }
        for (device, action) in zip(audio.devices, actions) {
            let item = NSMenuItem(title: device.name, action: #selector(MenuAction.run), keyEquivalent: "")
            item.target = action
            item.state = device.id == audio.current ? .on : .off
            menu.addItem(item)
        }
        island.holding = true
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        island.holding = false
        onInteract()
        _ = actions // menyu ochiq turganda amallar xotirada qolsin
    }
}

/// NSMenu bandini closure'ga ulaydi.
final class MenuAction: NSObject {
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func run() { action() }
}

/// Matn maydoni bor sahifalar uchun: maydon bosilganda klaviatura island'ga o'tadi, NowBar esa faol ilova bo'lmaydi.
final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    /// Hozir matn yozilyapti: kursor chetga chiqsa ham island yopilmaydi.
    var isTyping: Bool { isKeyWindow && firstResponder is NSTextView }
    /// Klaviatura boshqa oynaga o'tganda chaqiriladi (Esc, Cmd+Tab, boshqa joy bosildi).
    var onResignKey: () -> Void = {}

    /// Tezkor tugma bilan ochilgan: yopilguncha klaviatura island'da turadi, matn yozilmasa ham.
    private(set) var holdsKeyboard = false
    /// Shu holatda Esc va chap/o'ng strelkalar.
    var onCancel: () -> Void = {}
    var onTurn: (Int) -> Void = { _ in }

    func takeKeyboard() {
        holdsKeyboard = true
        makeKey()
    }

    override func keyDown(with event: NSEvent) {
        guard holdsKeyboard else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 53: onCancel()
        case 123: onTurn(-1)
        case 124: onTurn(1)
        default: break // boshqa tugmalar ovoz chiqarmasin
        }
    }

    override func cancelOperation(_ sender: Any?) { holdsKeyboard ? onCancel() : endTyping() }

    override func resignKey() {
        super.resignKey()
        onResignKey()
    }

    /// Yozilayotgan maydon yo'qolsa (sahifa almashdi, tahrir tugadi) klaviatura island'da qolib ketmasin.
    /// Keyingi aylanishda tekshiriladi: Enter bosilganda va maydondan maydonga o'tishda tanlov bir lahza bo'shaydi.
    @discardableResult
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let done = super.makeFirstResponder(responder)
        if isKeyWindow, !isTyping, !holdsKeyboard {
            DispatchQueue.main.async { [weak self] in
                if let self, !self.isTyping, !self.holdsKeyboard { self.endTyping() }
            }
        }
        return done
    }

    func endTyping() {
        holdsKeyboard = false
        guard isKeyWindow else { return }
        // Klaviatura avvalgi oynaga qaytsin: faol bo'lmagan ilovaning paneli buni faqat ekrandan olinganda qiladi.
        orderOut(nil)
        orderFrontRegardless()
        makeFirstResponder(nil) // qaytib chiqqan oynada AppKit birinchi maydonni o'zi tanlab qo'yadi
    }
}

final class HostingView<Content: View>: NSHostingView<Content> {
    /// Sichqoncha shu view ustida siljiganda yoki undan chiqqanda chaqiriladi.
    var onMouseMove: () -> Void = {}
    private var moveArea: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// Tugma yoki bo'sh joy bosilganda klaviatura foydalanuvchi ilovasida qoladi: uni faqat matn maydoni oladi.
    override var needsPanelToBecomeKey: Bool { false }

    // .activeAlways: NowBar hech qachon faol ilova bo'lmaydi, hodisalar baribir kelishi kerak.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let moveArea { removeTrackingArea(moveArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        moveArea = area
    }

    override func mouseMoved(with event: NSEvent) { super.mouseMoved(with: event); onMouseMove() }
    override func mouseEntered(with event: NSEvent) { super.mouseEntered(with: event); onMouseMove() }
    override func mouseExited(with event: NSEvent) { super.mouseExited(with: event); onMouseMove() }
}

// MARK: - Updates

/// NowBar menu bar ilovasi (Dock'da yo'q): Sparkle yangilanish oynasini fonda ochadi va u boshqa oynalar
/// ortida qolib ketadi. Shu delegat oynani oldinga chiqaradi.
final class UpdateDriverDelegate: NSObject, SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                             andInImmediateFocus immediateFocus: Bool) -> Bool {
        true
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                   state: SPUUserUpdateState) {
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - App

extension AppDelegate: SPUUpdaterDelegate {
    /// Fonda yuklangan yangilanish jim o'rnatilmaydi: avval o'zgarishlar ko'rsatiladi, o'rnatish vaqtini foydalanuvchi tanlaydi.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        update.ready(item, install: immediateInstallHandler)
        return true
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    static let loginConfiguredKey = "loginItemConfigured"
    private static let peekDuration: TimeInterval = 3
    /// Shuncha vaqt hech narsa qo'yilmasa island yashirinadi (qo'shiq almashish lahzasi hisobga olinmaydi).
    private static let emptyGrace: TimeInterval = 1.5
    private static let mouseEvents: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
    /// Kursor shuncha vaqt qimirlamasa kuzatuv taymeri o'chadi.
    private static let mouseIdleDelay: TimeInterval = 0.5
    /// Island yopilish animatsiyasi ko'rinib ulgursin.
    private static let menuBarHideDelay: TimeInterval = 0.4

    private let player = Player.shared
    private let island = Island()
    // Avtoyangilanish: Info.plist'dagi SUFeedURL (appcast.xml) ni fonda tekshiradi.
    private let updateDriverDelegate = UpdateDriverDelegate()
    private lazy var updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self,
                                                            userDriverDelegate: updateDriverDelegate)
    private let update = UpdateController()
    private var panel: IslandPanel!
    private var desktopMarker: NSPanel!
    private var hiddenInFullScreen = false
    private var screenFrame = NSRect.zero
    private var displays: [Display] = []
    private var display: Display?
    private var follower = DisplayFollower()
    private var displayMove: DispatchWorkItem?
    /// Island boshqa ekranga ko'chyapti: shu lahza ko'rinmaydi, sakrash sezilmaydi.
    private var moving = false
    private static let displayFade: TimeInterval = 0.12
    /// Belgi oynasi yangi ekranda chizilib ulgursin: to'liq ekran shu bo'yicha aniqlanadi.
    private static let markerDelay: TimeInterval = 0.1
    private static let markerSettle: TimeInterval = 0.5
    private var hovering = false
    private var peek: DispatchWorkItem?
    private var hideWork: DispatchWorkItem?
    private let welcome = WelcomeController()
    private lazy var feedback = FeedbackController(player: player)
    private lazy var settings = SettingsWindowController(player: player, island: island)
    private var lastTitle = ""
    private var mouseTimer: Timer?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var scrollMonitor: Any?
    private var typingMonitor: Any?
    /// Island o'zi (ovoz, modul xabari) ochilgandagi kursor joyi: kursor qimirlamaguncha island ostida qolgani hover hisoblanmaydi,
    /// aks holda HUD yopilmay qolardi.
    private var peekMouse: NSPoint?
    /// Klaviaturadan ovoz o'zgarganda island shuncha vaqt ochiq turadi.
    private static let volumePeekDuration: TimeInterval = 1.5
    private var waitingNotice: Notice?
    /// Menyu satridagi belgidan ochilgan island, kursor ustiga kelmasa, shuncha vaqtdan keyin yopiladi.
    private static let pinDuration: TimeInterval = 8
    private var pins: MenuBarPins?
    /// Island pastlashganda (boshqa sahifa, bosh sahifadan qator ketdi) kursor island'dan tashqarida qolishi mumkin: u island ustiga qaytguncha yoki
    /// eski balandlikdan ham chiqib ketguncha island yopilmaydi.
    private var heldHeight: CGFloat = 0
    private enum Swipe { case undecided(CGFloat, CGFloat), pages(CGFloat), done, other }
    private var swipe = Swipe.other
    private static let swipeSlop: CGFloat = 4
    private static let swipeDistance: CGFloat = 40
    private var lastMouse = NSPoint.zero
    private var lastMouseMove = Date.distantPast
    /// Island to'liq ekranda menyu satri bilan birga vaqtincha ko'rsatilganmi.
    private var shownWithMenuBar = false
    private var menuBarHide: DispatchWorkItem?
    private var subscriptions = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Installer.offerToMove() { return } // Applications'dagi nusxa ochilyapti
        _ = updater // Sparkle'ni ishga tushiradi (lazy)

        // Birinchi ishga tushishda o'zini login item qilib qo'yadi: built-in kabi doim fonda turadi.
        // Keyin foydalanuvchi sozlamalardan o'chirsa, qayta yoqmaydi. Vaqtinchalik joydan (DMG) ro'yxatga olinmaydi.
        if !Installer.isTemporaryLocation, !UserDefaults.standard.bool(forKey: Self.loginConfiguredKey) {
            try? SMAppService.mainApp.register()
            UserDefaults.standard.set(true, forKey: Self.loginConfiguredKey)
        }

        island.checkForUpdates = { [weak self] in
            guard let self else { return }
            if self.update.isPending { return self.update.show(activate: true) } // allaqachon yuklangan
            NSApp.activate(ignoringOtherApps: true) // Sparkle oynasi boshqa oynalar ortida qolmasin
            self.updater.checkForUpdates(nil)
        }
        island.autoUpdate = updater.updater.automaticallyDownloadsUpdates
        island.$autoUpdate
            .dropFirst()
            .sink { [weak self] in self?.updater.updater.automaticallyDownloadsUpdates = $0 }
            .store(in: &subscriptions)
        island.showGuide = { [weak self] in self?.welcome.show() }
        island.showFeedback = { [weak self] in self?.feedback.show() }
        island.showSettings = { [weak self] in self?.settings.show() }
        island.modules.showSettings = { [weak self] in self?.settings.show(module: $0) }
        AppMenu.install { [weak self] in self?.settings.show() }

        buildPanel()
        layoutPanel()

        player.$track
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.trackChanged($0) }
            .store(in: &subscriptions)
        player.$display
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.displayChanged($0) }
            .store(in: &subscriptions)
        Lyrics.shared.$mode.combineLatest(Lyrics.shared.$open, Lyrics.shared.$state.removeDuplicates())
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncLyrics() }
            .store(in: &subscriptions)
        Lyrics.shared.$onLockScreen
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncLyrics() }
            .store(in: &subscriptions)
        // objectWillChange o'zgarishdan oldin keladi: bu yerda hali eski balandlik.
        island.objectWillChange
            .sink { [weak self] _ in
                guard let self, self.hovering else { return }
                self.heldHeight = max(self.heldHeight, self.island.hoverSize.height)
            }
            .store(in: &subscriptions)
        // Sozlamalarda yoqilgan zahoti emas, pleyer sahifasiga qaytilganda so'raladi.
        island.$page
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncLyrics() }
            .store(in: &subscriptions)

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.layoutPanel() }

        listenToVolume()
        listenToModules()
        pins = MenuBarPins(player: player, island: island) { [weak self] in self?.openFromMenuBar($0) } close: { [weak self] in
            guard let self, !self.hovering, !self.panel.holdsKeyboard else { return } // macOS fokus ko'chganda ham yopishni so'raydi
            self.setExpanded(false)
        }
        player.start()
        startMouseTracking()

        Shortcut.shared.start { [weak self] in self?.toggleFromShortcut() }

        welcome.showIfNeeded()
    }

    /// NowBar ishlab turganda uni qayta ochish (Applications, Spotlight): sozlamalar oynasi ochiladi.
    /// Menu bar belgisi yo'q, shuning uchun bu sozlamalarga ikkinchi yo'l.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard panel != nil else { return false } // hali "Ko'chirilsinmi?" oynasi ochiq
        settings.show()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        player.stop()
        island.modules.stop()
    }

    // MARK: Panel

    private func buildPanel() {
        panel = IslandPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        island.$hideInFullScreen
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateFullScreenVisibility() }
            .store(in: &subscriptions)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // To'liq ekranda menyu satri balandligi o'qilmaydi: undan chiqilganda kapsula haqiqiy satrga moslanadi.
            if self?.island.floating == true { self?.layoutPanel() }
            self?.updateFullScreenVisibility()
        }
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.appearance = NSAppearance(named: .darkAqua) // island doim qora: matn maydonlari yorug' rejimda ham o'qilsin
        panel.ignoresMouseEvents = true
        // Kursor chetda turib yozish tugasa, sichqoncha qimirlashini kutmay island yopiladi.
        panel.onResignKey = { [weak self] in
            DispatchQueue.main.async {
                if self?.panel.holdsKeyboard == true { self?.closeFromShortcut() }
                self?.trackMouse()
            }
        }
        panel.onCancel = { [weak self] in self?.closeFromShortcut() }
        panel.onTurn = { [weak self] in self?.island.turnPage($0) }

        desktopMarker = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        desktopMarker.collectionBehavior = [.canJoinAllSpaces, .fullScreenNone, .stationary, .ignoresCycle]
        desktopMarker.hidesOnDeactivate = false
        desktopMarker.backgroundColor = .clear
        desktopMarker.isOpaque = false
        desktopMarker.ignoresMouseEvents = true
        desktopMarker.orderFrontRegardless()

        let host = HostingView(rootView: IslandView(player: player, island: island))
        host.sizingOptions = []
        host.onMouseMove = { [weak self] in self?.wakeMouseTracking() }
        panel.contentView = host
        panel.orderFrontRegardless()
    }

    /// Island ekranida hozir to'liq ekrandagi ilova turibdimi: belgi oynasi faqat oddiy Space'larda bo'ladi.
    /// `isOnActiveSpace` emas: u klaviatura fokusidagi ekranga qaraydi, ikkinchi monitordagi to'liq ekran ham
    /// island'ni yashirib yuborardi. Window server esa belgi island ekranida hozir ko'rinayotganini aytadi.
    private var isFullScreen: Bool {
        let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(desktopMarker.windowNumber))
            as? [[String: Any]]
        return info?.first?[kCGWindowIsOnscreen as String] as? Bool != true
    }

    /// Panel barcha Space'larda turadi (macOS uni to'liq ekranga keyin qo'shmaydi), yashirish esa shaffoflik bilan.
    private func updateFullScreenVisibility() {
        let hidden = island.hideInFullScreen && isFullScreen && !shownWithMenuBar
        guard hidden != hiddenInFullScreen else { return }
        hiddenInFullScreen = hidden
        updateAlpha()
        syncLyrics() // ko'rinmaydigan qator uchun so'rov ketmasin
        showWaitingNotice()
        trackMouse() // yashirin panel sichqonchani ushlab qolmasin
    }

    private func updateAlpha() { panel.animator().alphaValue = hiddenInFullScreen || moving ? 0 : 1 }

    /// Menyu satri oynasi hozir island ekranida ko'rinyaptimi. Oyna joyini o'qish uchun ruxsat kerak emas.
    private var isMenuBarOpen: Bool {
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        // Quartz koordinatalari asosiy ekranning yuqori chap burchagidan pastga qarab o'sadi.
        let top = (NSScreen.screens.first?.frame.maxY ?? 0) - screenFrame.maxY
        return windows.contains { window in
            guard window[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.mainMenuWindow)),
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return false }
            return abs(frame.minX - screenFrame.minX) < 1 && frame.maxY > top + frame.height / 2 && frame.minY <= top
        }
    }

    /// Notch bor ekranni afzal ko'radi, yo'q bo'lsa asosiy ekran.
    /// `target` - kursor rejimida island ko'chadigan ekran.
    private func layoutPanel(on target: CGDirectDisplayID? = nil) {
        displays = NSScreen.screens.map(Display.init)
        guard let screen = Display.pick(displays, island.display, current: target ?? display?.id,
                                        mouse: NSEvent.mouseLocation) else { return }
        if let display, display.id != screen.id { leaveDisplay() }
        display = screen
        screenFrame = screen.frame

        // Notch'dan kapsulaga o'tish animatsiya emas: bu boshqa ekran.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { island.fit(screen) }

        // Panel eng katta holatdan (sozlamalar sahifasi) biroz kattaroq: soya kesilmasligi uchun.
        let size = NSSize(width: Island.expandedWidth + 80, height: island.notch.height + Island.maxBody + 50)
        panel.setFrame(screen.panelFrame(size), display: true)
        desktopMarker.setFrameOrigin(NSPoint(x: screenFrame.midX, y: screenFrame.midY))
        // Ekran almashishi Space almashishi emas: to'liq ekran belgi o'rnashgach qayta tekshiriladi.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.markerSettle) { [weak self] in
            self?.updateFullScreenVisibility()
        }
    }

    /// Eski ekranga tegishli holat yangisiga o'tmasin.
    private func leaveDisplay() {
        menuBarHide?.cancel()
        menuBarHide = nil
        shownWithMenuBar = false
        heldHeight = 0
        // Ochiq turgan ekran uzildi: kursor endi island ustida emas.
        if island.expanded {
            hovering = false
            peek?.cancel()
            setExpanded(false)
        }
    }

    /// Island faqat yopiq turganda ko'chadi. Kursor tinch qolsa sichqoncha taymeri o'chadi, shuning uchun kutish
    /// o'z taymerida.
    private func followDisplay(_ mouse: NSPoint) {
        displayMove?.cancel()
        displayMove = nil
        guard let display, !moving, !hovering, !island.expanded else { return follower.reset() }
        let target: Display?
        let dwell: TimeInterval
        if island.display == .cursor {
            target = displays.first { $0.contains(mouse) }
            dwell = target?.isAtTop(mouse) == true ? DisplayFollower.topDwell : DisplayFollower.dwell
        } else {
            target = Display.pick(displays, island.display, current: display.id, mouse: mouse)
            dwell = DisplayFollower.chosenDwell
        }
        guard let target, var wait = follower.wait(to: target.id, from: display.id, dwell: dwell,
                                                   now: ProcessInfo.processInfo.systemUptime) else { return }
        // Oyna yoki fayl sudralyapti: qo'yib yuborilguncha island joyidan qo'zg'almaydi.
        if NSEvent.pressedMouseButtons != 0 { wait = max(wait, DisplayFollower.chosenDwell) }
        guard wait > 0 else { return move(to: target.id) }
        let work = DispatchWorkItem { [weak self] in self?.followDisplay(NSEvent.mouseLocation) }
        displayMove = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    /// Eski ekranda so'nadi, yangisida paydo bo'ladi: ekranlar orasida uchib o'tmaydi.
    private func move(to id: CGDirectDisplayID) {
        follower.reset()
        moving = true
        // Odatdagi 0.25 s emas: panel ko'chguncha to'liq so'nib ulgursin.
        NSAnimationContext.runAnimationGroup {
            $0.duration = Self.displayFade
            updateAlpha()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.displayFade + 0.03) { [weak self] in
            guard let self else { return }
            // Shu lahzada xabar ochildi: u eski ekranda ko'rinadi, ko'chish island yopilgach qaytadan boshlanadi.
            guard !self.island.expanded else {
                self.moving = false
                return self.updateAlpha()
            }
            self.layoutPanel(on: id)
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.markerDelay) {
                self.moving = false
                self.updateFullScreenVisibility()
                self.updateAlpha()
                self.trackMouse()
            }
        }
    }

    // MARK: State

    private func trackChanged(_ t: Track) {
        // Qo'shiq almashganda pleyer bir lahza "bo'sh" holat yuboradi. Uni darhol ko'rsatsak island
        // yopilib-ochilib ketadi, shuning uchun bo'shliq faqat ma'lum vaqt davom etsagina yashiramiz.
        guard !t.title.isEmpty else {
            guard hideWork == nil else { return }
            let work = DispatchWorkItem { [weak self] in
                self?.hideWork = nil
                self?.updateVisibility(hasTrack: false)
            }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.emptyGrace, execute: work)
            return
        }
        hideWork?.cancel()
        hideWork = nil
        updateVisibility(hasTrack: true)
    }

    /// Ekrandagi qo'shiq almashganda island 3 soniyaga ochiladi (allaqachon ochiq bo'lsa, ochiq qoladi).
    private func displayChanged(_ t: Track) {
        defer { lastTitle = t.title }
        syncLyrics()
        guard !lastTitle.isEmpty, t.title != lastTitle, !hovering, !panel.holdsKeyboard, island.page == .player else { return }
        showTemporarily(page: .player, for: Self.peekDuration)
    }

    /// Island'ni ochadi va berilgan vaqtdan keyin yopadi (sichqoncha ustida bo'lmasa).
    private func showTemporarily(page: Island.Page, for duration: TimeInterval) {
        island.page = page
        setExpanded(true)
        peek?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.hovering, !self.panel.holdsKeyboard else { return }
            self.setExpanded(false)
        }
        peek = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    private func openFromMenuBar(_ page: Island.Page) {
        if hiddenInFullScreen {
            shownWithMenuBar = true
            updateFullScreenVisibility()
        }
        peekMouse = NSEvent.mouseLocation
        showTemporarily(page: page, for: Self.pinDuration)
    }

    /// Tezkor tugma: ochadi va klaviaturani oladi, ikkinchi marta bosilsa yopadi.
    private func toggleFromShortcut() {
        if panel.holdsKeyboard { return closeFromShortcut() }
        // Hozirgina yopilgan bo'lsa kutib turgan yashirish ochiq island'ni olib ketmasin.
        menuBarHide?.cancel()
        menuBarHide = nil
        if hiddenInFullScreen {
            shownWithMenuBar = true
            updateFullScreenVisibility()
        }
        peek?.cancel()
        peekMouse = NSEvent.mouseLocation
        let chosen = Shortcut.shared.page.flatMap { page in island.pages.first { $0.key == page } }
        island.page = chosen ?? openingPage
        panel.takeKeyboard()
        setExpanded(true)
    }

    private func closeFromShortcut() {
        hovering = false
        setExpanded(false)
        // Kursor notch ustida turgan bo'lsa ham island yopiq qoladi, qimirlaguncha.
        peekMouse = NSEvent.mouseLocation
        followMenuBar(NSEvent.mouseLocation)
        showWaitingNotice()
    }

    private var openingPage: Island.Page {
        Island.opening(playing: player.display.isPlaying, hasTrack: island.hasTrack,
                       active: island.modules.active.map { (.module($0.module.id), $0.activity.level) })
    }

    private func updateVisibility(hasTrack: Bool) {
        if island.hasTrack != hasTrack {
            island.hasTrack = hasTrack
            syncLyrics()
        }
        syncVisible()
    }

    /// Qo'shiq (yoki faol modul) bo'lsa island doim ko'rinadi, bo'lmasa faqat ochiq paytda (hover yoki sozlamalar).
    private func syncVisible() {
        let visible = island.hasTrack || island.expanded || !island.modules.active.isEmpty
        if island.visible != visible { island.visible = visible }
    }

    /// Matn faqat kursor island ustida turganda ochiladi va shundagina so'raladi. Qo'shiq almashganda yoki ovoz
    /// o'zgarganda island bir zum ochilsa, ixcham holda qoladi. Yopiq island ostidagi qator yoqilgan bo'lsa,
    /// matn har bir yangragan qo'shiq uchun so'raladi, qator esa matn topilgandagina chiqadi.
    private func syncLyrics() {
        let lyrics = Lyrics.shared
        let ready = island.page == .player && island.hasTrack && lyrics.enabled
        let supported = Lyrics.supports(player.display)
        // Yangi qo'shiqning ijrochisi yoki davomiyligi kechikib kelishi mumkin: ochiq turgan matn joyi shu zahoti
        // yig'ilsa, kursor island'dan tashqarida qolib, island yopilib ketardi.
        let show = ready && (hovering || panel.holdsKeyboard) && lyrics.open && (supported || island.showsLyrics)
        let line = ready && supported && lyrics.mode == .always && player.display.isPlaying && !hiddenInFullScreen
        // Qulf ekranidagi pleyer matnni island'ning holatidan qat'i nazar ko'rsatadi.
        let locked = lyrics.onLockScreen && lyrics.enabled && supported
        if show || line || locked { lyrics.load(player.display) } else { lyrics.cancel() }
        if island.showsLyrics != show { island.showsLyrics = show }
        let showLine = line && lyrics.hasLines
        if island.showsLyricsLine != showLine { island.showsLyricsLine = showLine }
    }

    private func setExpanded(_ value: Bool) {
        syncLyrics()
        if island.expanded != value { island.expanded = value }
        if !value, island.page != .player { island.page = .player }
        if !value {
            peekMouse = nil
            panel.endTyping()
        }
        panel.ignoresMouseEvents = !value
        syncVisible()
    }

    private func listenToModules() {
        let modules = island.modules
        modules.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                // Ochiq turgan modul o'chirildi.
                if case .module = self.island.page, !self.island.pages.contains(self.island.page) { self.island.page = .home }
                self.syncVisible()
            }
            .store(in: &subscriptions)
        modules.notices
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.show($0) }
            .store(in: &subscriptions)
        modules.pointer
            .sink { [weak self] in self?.trackMouse() }
            .store(in: &subscriptions)
        modules.start()
    }

    /// O'zi ochiladigan xabar. Foydalanuvchi island bilan ishlayotgan bo'lsa sahifa uning qo'li ostida almashmaydi.
    private func show(_ notice: Notice) {
        guard !hovering, !panel.holdsKeyboard, !hiddenInFullScreen else {
            if notice.waits { waitingNotice = notice }
            return
        }
        if notice.waits { waitingNotice = nil }
        island.notice = notice
        peekMouse = NSEvent.mouseLocation
        showTemporarily(page: notice.page.map { .module($0) } ?? .notice, for: notice.duration)
    }

    /// Kursor island'dan ketdi yoki to'liq ekran yopildi: kutib turgan xabar endi chiqadi.
    private func showWaitingNotice() {
        guard let notice = waitingNotice, !hovering, !panel.holdsKeyboard, !hiddenInFullScreen else { return }
        waitingNotice = nil
        if notice.isCurrent() { show(notice) }
    }

    /// Ovoz uchun ikki yo'l: ochiq island ustida scroll (trackpad yoki g'ildirak) va klaviatura tugmalari (HUD).
    private func listenToVolume() {
        // Panel faqat island ochiq paytda sichqoncha hodisalarini oladi: yopiq island ustidagi scroll boshqa ilovaga ketadi.
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            if self?.turnPage(with: event) == true { return nil }
            // Faqat island ustida: sozlamalar oynasidagi scroll ovozni o'zgartirmasin.
            guard let self, event.window === self.panel, self.island.expanded, self.island.hasTrack,
                  self.island.page == .player, AudioOutput.shared.canSetVolume else { return event }
            // Barmoqlar yuqoriga (yoki g'ildirak oldinga) - ovoz balandroq, "natural scrolling"dan qat'i nazar.
            let up = event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
            let delta = event.hasPreciseScrollingDeltas ? up / 300 : up * 0.03
            guard delta != 0 else { return nil }
            AudioOutput.shared.adjustVolume(by: Float(delta))
            self.island.volumeNudge += 1
            return nil
        }
        AudioOutput.shared.changedOutside
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                // Faqat yopiq island uchun HUD. Ochiq island'da progress joyida qoladi, 🔊 belgisi darajani ko'rsatadi:
                // aks holda har tugma bosilganda progress harakatsiz ovoz yo'lagiga almashib, "qotgandek" ko'rinardi.
                guard let self, self.island.hasTrack, !self.island.expanded, !self.hiddenInFullScreen else { return }
                self.peekMouse = NSEvent.mouseLocation
                self.showTemporarily(page: .player, for: Self.volumePeekDuration)
                self.island.volumeNudge += 1
            }
            .store(in: &subscriptions)
    }

    /// Ochiq island ustida yonga surish sahifani almashtiradi. Yo'nalish harakat boshida aniqlanadi va oxirigacha
    /// o'zgarmaydi: ovozni sozlayotganda sahifa, sahifani almashtirayotganda ovoz o'zgarib ketmasin.
    /// true - hodisa sahifa uchun ishlatildi.
    private func turnPage(with event: NSEvent) -> Bool {
        // Aniq qadamli sichqonchalarda bosqich yo'q: ular doim ovoz uchun.
        guard event.hasPreciseScrollingDeltas, event.phase != [] || event.momentumPhase != [],
              island.expanded, event.window === panel else { return false }
        // Yonga suriladigan ro'yxat ustida barmoqlar ro'yxatni suradi, sahifani emas.
        if event.phase == .began { swipe = isOverSideScroll(event) ? .other : .undecided(0, 0) }
        switch swipe {
        case .undecided(let x, let y):
            let x = x + event.scrollingDeltaX, y = y + event.scrollingDeltaY
            swipe = .undecided(x, y)
            guard max(abs(x), abs(y)) > Self.swipeSlop else { return abs(x) > abs(y) }
            swipe = abs(x) > abs(y) ? .pages(x) : .other
        case .pages(let x):
            let x = x + event.scrollingDeltaX
            swipe = .pages(x)
            guard abs(x) > Self.swipeDistance else { return true }
            swipe = .done // bitta surish - bitta sahifa, inersiya hisobga olinmaydi
            // Barmoqlar chapga ketsa keyingi sahifa, "natural scrolling"dan qat'i nazar.
            island.turnPage((event.isDirectionInvertedFromDevice ? x : -x) < 0 ? 1 : -1)
        case .done: break
        case .other: return false
        }
        if case .other = swipe { return false }
        return true
    }

    private func isOverSideScroll(_ event: NSEvent) -> Bool {
        guard let scroll = panel.contentView?.hitTest(event.locationInWindow)?.enclosingScrollView,
              let document = scroll.documentView else { return false }
        return document.frame.width > scroll.contentView.bounds.width + 1
    }

    /// Kursor tinch turganda hech narsa ishlamaydi: birinchi harakat hodisasi 20 Hz taymerni uyg'otadi,
    /// kursor to'xtagach taymer o'chadi. Har bir hodisani alohida hisoblash qimmat (sekundiga 100+ marta keladi),
    /// shuning uchun taymer ishlayotganda global monitor olib turiladi.
    /// Sichqoncha hodisalari uchun macOS'dan ruxsat so'ralmaydi (klaviaturadan farqli).
    private func startMouseTracking() {
        // Global monitor o'z oynalarimiz ustidagi hodisani bermaydi: ular uchun lokal monitor va HostingView.
        // Surish island tashqarisida tugasa, kursor qimirlamasa ham island yopilsin.
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: Self.mouseEvents.union(.leftMouseUp)) { [weak self] event in
            self?.wakeMouseTracking()
            if event.type == .leftMouseUp { DispatchQueue.main.async { self?.trackMouse() } }
            return event
        }
        // Island o'lchami o'zgarsa kursor qimirlamasa ham uning ichida yoki tashqarisida qolishi mumkin.
        island.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.trackMouse() }
            .store(in: &subscriptions)
        // Matn yozib turib boshqa joy bosilsa, yozish tugaydi va island yopiladi.
        typingMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            guard let self, self.panel.isTyping || self.panel.holdsKeyboard,
                  // Yapon, xitoy va shu kabi tillarda variantlar oynasi ham boshqa jarayonniki.
                  (self.panel.firstResponder as? NSTextView)?.hasMarkedText() != true else { return }
            if self.panel.holdsKeyboard { return self.closeFromShortcut() }
            self.panel.endTyping()
            self.trackMouse()
        }
        waitForMouse()
    }

    private func waitForMouse() {
        mouseTimer?.invalidate()
        mouseTimer = nil
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: Self.mouseEvents) { [weak self] _ in
            self?.wakeMouseTracking()
        }
    }

    private func wakeMouseTracking() {
        guard mouseTimer == nil else { return }
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        globalMouseMonitor = nil
        lastMouse = NSEvent.mouseLocation
        lastMouseMove = Date()
        trackMouse()
        mouseTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self else { return }
            let mouse = NSEvent.mouseLocation
            if mouse != self.lastMouse {
                self.lastMouse = mouse
                self.lastMouseMove = Date()
                self.trackMouse()
            } else if Date().timeIntervalSince(self.lastMouseMove) > Self.mouseIdleDelay {
                self.waitForMouse()
            }
        }
    }

    private func trackMouse() {
        let size = island.hoverSize
        var rect = NSRect(x: screenFrame.midX - size.width / 2, y: screenFrame.maxY - size.height,
                          width: size.width, height: size.height + 1)
        if island.expanded { rect = rect.insetBy(dx: -6, dy: -6) }
        let dragging = island.modules.all.first(where: \.isDragging)
        dragging?.dragMoved(over: hiddenInFullScreen ? .zero : rect)

        let mouse = NSEvent.mouseLocation
        if hovering, heldHeight > size.height, !rect.contains(mouse) {
            rect.origin.y -= heldHeight - size.height
            rect.size.height += heldHeight - size.height
        } else {
            heldHeight = 0
        }
        if let peek = peekMouse {
            guard mouse != peek else { return }
            peekMouse = nil
        }
        followMenuBar(mouse)
        var inside = !hiddenInFullScreen && !moving && rect.contains(mouse)
        // Slayder surilayotganda yoki qurilma menyusi ochiq turganda kursor chetga chiqsa ham island yopilmaydi.
        let pressed = NSEvent.pressedMouseButtons & 1 != 0 && dragging == nil
        if hovering, island.holding || panel.isTyping || pressed { inside = true }
        if inside != hovering {
            hovering = inside
            peek?.cancel()
            if inside, let dragging {
                island.page = .module(dragging.id)
            } else if inside, !island.expanded || island.page == .notice {
                island.page = openingPage
            }
            setExpanded(inside)
            if !inside { showWaitingNotice() }
        }
        followDisplay(mouse)
    }

    /// To'liq ekranda menyu satri ochilsa, yashirilgan island ham u bilan birga chiqadi va kursor menyu satridan
    /// (yoki ochiq island'dan) ketgach yashirinadi.
    private func followMenuBar(_ mouse: NSPoint) {
        guard island.hideInFullScreen else { return }
        let overMenuBar = mouse.x >= screenFrame.minX && mouse.x <= screenFrame.maxX
            && mouse.y <= screenFrame.maxY && mouse.y >= screenFrame.maxY - (island.menuBar ?? island.notch.height)
        if !shownWithMenuBar {
            guard hiddenInFullScreen, overMenuBar,
                  mouse.y >= screenFrame.maxY - 2 || isMenuBarOpen else { return }
            shownWithMenuBar = true
            updateFullScreenVisibility()
        } else if hovering || overMenuBar || pins?.isOpen == true || panel.holdsKeyboard {
            menuBarHide?.cancel()
            menuBarHide = nil
        } else if menuBarHide == nil {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.menuBarHide = nil
                self.shownWithMenuBar = false
                self.updateFullScreenVisibility()
            }
            menuBarHide = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.menuBarHideDelay, execute: work)
        }
    }
}

@main
enum Main {
    static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--render-assets"), i + 1 < args.count {
            MainActor.assumeIsolated { AssetRenderer.run(to: URL(fileURLWithPath: args[i + 1])) }
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
