import Foundation
import SwiftUI

/// Sinxron qo'shiq matni (LRCLIB). Sukut bo'yicha o'chiq: yoqilsa, qo'shiq nomi, ijrochisi va davomiyligi
/// lrclib.net'ga yuboriladi - faqat matn ochiq turgan paytda (`.always` da har bir yangragan qo'shiq uchun).
final class Lyrics: ObservableObject {
    struct Line: Equatable {
        let time: Double
        let text: String
    }

    enum State: Equatable { case loading, found([Line]), missing, failed }

    /// Sozlamalardagi tanlov: o'chiq, faqat ochiq island'da, yoki yopiq island ostida ham.
    enum Mode: Int, CaseIterable { case off, open, always }

    private struct Song: Hashable {
        let title: String
        let artist: String
        let duration: Int
    }

    private struct Record: Decodable {
        let trackName: String?
        let artistName: String?
        let duration: Double?
        let syncedLyrics: String?
    }

    /// Server xatosi: `retryAfter` soniyagacha qayta so'ralmaydi.
    private struct ServerError: Error { let retryAfter: Double }

    static let shared = Lyrics()
    private static let enabledKey = "lyricsEnabled"
    private static let lineKey = "lyricsLine"
    private static let openKey = "lyricsOpen"
    private static let api = "https://lrclib.net/api/"
    /// Qo'shiqdan qo'shiqqa tez o'tilganda har biriga so'rov ketmasin.
    private static let settleDelay = Duration.milliseconds(400)
    private static let retryDelay: Double = 10
    /// Boshqa versiya (konsert, remiks) matni qo'shiqqa mos tushmaydi: davomiylik shundan ko'p farq qilmasin.
    private static let durationTolerance = 2.0
    /// LRCLIB qabul qiladigan davomiylik.
    private static let durations = 1.0...3600.0

    /// Sozlamalardagi ruxsat. O'chiq bo'lsa tugma ham ko'rinmaydi, so'rov ham ketmaydi.
    @Published private(set) var mode: Mode = !UserDefaults.standard.bool(forKey: enabledKey) ? .off
        : UserDefaults.standard.bool(forKey: lineKey) ? .always : .open
    var enabled: Bool { mode != .off }
    /// Pleyerdagi tugma: matn ochiqmi.
    @Published private(set) var open = UserDefaults.standard.object(forKey: openKey) as? Bool ?? true
    @Published private(set) var state = State.loading
    /// Qulf ekranida pleyer turibdi: yoqilgan matn o'sha yerda ham chiqadi.
    @Published var onLockScreen = false

    private var song: Song?
    private var task: Task<Void, Never>?
    /// Topilmagan qo'shiq bo'sh ro'yxat bo'lib saqlanadi: qayta so'ralmaydi.
    private var cache: [Song: [Line]] = [:]
    private var retryAt = Date.distantPast
    /// Tarmoqqa chiqadigan boshqa modullar ham shuni ishlatadi.
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        // LRCLIB ilovalardan nomi va havolasini yozishni so'raydi.
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        config.httpAdditionalHeaders = ["User-Agent": "NowBar/\(version) (https://nowbar.renth.uz)"]
        return URLSession(configuration: config)
    }()

    private init() {}

    func setMode(_ value: Mode) {
        mode = value
        UserDefaults.standard.set(value != .off, forKey: Self.enabledKey)
        UserDefaults.standard.set(value == .always, forKey: Self.lineKey)
    }

    var hasLines: Bool { if case .found = state { return true } else { return false } }

    func toggleOpen() {
        open.toggle()
        UserDefaults.standard.set(open, forKey: Self.openKey)
    }

    /// Dizaynni tekshirish rasmlari uchun namunaviy matn. Sozlamalarga yozilmaydi.
    func showDemo(enabled: Bool) {
        mode = enabled ? .always : .off
        state = .found([Line(time: 80, text: "Yulduzlar ostida yurdik tong otguncha, shahar chiroqlari bizga yo'l ko'rsatdi"),
                        Line(time: 90, text: "Radio past ovozda kuylardi")])
    }

    /// Davomiyligi noma'lum efir (radio, YouTube live) uchun sinxron matn bo'lmaydi.
    static func supports(_ track: Track) -> Bool {
        !track.title.isEmpty && !track.artist.isEmpty && durations.contains(track.duration)
    }

    // MARK: Loading

    func load(_ track: Track) {
        guard Self.supports(track) else {
            cancel()
            song = nil
            state = .missing
            return
        }
        let new = Song(title: track.title, artist: track.artist, duration: Int(track.duration.rounded()))
        guard new != song else { return }
        cancel()
        if let lines = cache[new] {
            song = new
            state = lines.isEmpty ? .missing : .found(lines)
            return
        }
        let wait = retryAt.timeIntervalSinceNow
        guard wait <= 0 else {
            song = nil
            state = .failed
            // Oldingi qo'shiqdagi xato bunisiga butun qo'shiq davomida yopishib qolmasin.
            task = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                self?.load(track)
            }
            return
        }
        song = new
        state = .loading
        task = Task { @MainActor [weak self, session = Self.session] in
            try? await Task.sleep(for: Self.settleDelay)
            guard !Task.isCancelled else { return }
            do {
                let lines = try await Self.fetch(new, session)
                guard !Task.isCancelled, let self else { return }
                self.cache[new] = lines
                self.state = lines.isEmpty ? .missing : .found(lines)
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.song = nil // keyingi ochilishda qayta uriniladi
                self.retryAt = Date().addingTimeInterval((error as? ServerError)?.retryAfter ?? Self.retryDelay)
                self.state = .failed
            }
        }
    }

    /// Matn yopildi: tugallanmagan so'rov to'xtatiladi, yuklangan matn esa joyida qoladi.
    func cancel() {
        task?.cancel()
        task = nil
        if state == .loading { song = nil }
    }

    private static func fetch(_ song: Song, _ session: URLSession) async throws -> [Line] {
        let exact: Record? = try await request("get", ["track_name": song.title, "artist_name": song.artist,
                                                       "duration": String(song.duration)], session)
        if let lines = exact?.syncedLyrics.map(parse), !lines.isEmpty { return lines }

        // Brauzerda nom "Ijrochi - Qo'shiq (Official Video)" ko'rinishida keladi: tozalab qidiramiz.
        // Spotify'da esa " - " versiyani bildiradi ("Nomi - Radio Edit"), shuning uchun ijrochi bilan ham so'raladi.
        let title = cleaned(song.title)
        let artist = cleaned(song.artist)
        let named = plain(title).contains(plain(artist)) ? title : title + " " + artist
        for query in named != title && title.contains(" - ") ? [named, title] : [named] {
            let found: [Record] = try await request("search", ["q": query], session) ?? []
            let lines = found
                .filter { matches(title: $0.trackName, artist: $0.artistName, duration: $0.duration, song.title, song.artist, song.duration) }
                .sorted { difference($0, song) < difference($1, song) }
                .lazy.compactMap { $0.syncedLyrics.map(parse) }
                .first { !$0.isEmpty }
            if let lines { return lines }
        }
        return []
    }

    private static func difference(_ record: Record, _ song: Song) -> Double {
        abs((record.duration ?? 0) - Double(song.duration))
    }

    /// 404 - nil (matn yo'q), boshqa xatolar tashlanadi.
    private static func request<T: Decodable>(_ path: String, _ query: [String: String], _ session: URLSession) async throws -> T? {
        var url = URLComponents(string: api + path)!
        url.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        // URLComponents "+" ni o'zgartirmaydi, server esa uni bo'sh joy deb o'qiydi ("Florence + The Machine").
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        let (data, response) = try await session.data(from: url.url!)
        let http = response as? HTTPURLResponse
        switch http?.statusCode {
        case 200: return try JSONDecoder().decode(T.self, from: data)
        case 404: return nil
        default:
            throw ServerError(retryAfter: http?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? retryDelay)
        }
    }

    // MARK: Matching & parsing

    /// Video va remaster izohlari hamda YouTube kanali qo'shimchalarini olib tashlaydi.
    static func cleaned(_ text: String) -> String {
        let noise = #"(?i)\s*[(\[][^)\]]*(official|video|audio|lyric|visuali[sz]er|remaster|\bhd\b|\b4k\b)[^)\]]*[)\]]"#
            + #"|\s+-\s+[^-]*remaster[^-]*$|\s+-\s+topic$|vevo$"#
        return text.replacingOccurrences(of: noise, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// Qidiruv o'xshash nomlarni ham beradi: nomi, ijrochisi va davomiyligi mos kelmagani olinmaydi.
    /// Nom to'liq sarlavhaga yoki uning " - " bilan ajratilgan bir bo'lagiga teng bo'lishi shart: shunchaki ichida
    /// uchrasa, ijrochi nomidagi qo'shiq ("Black Sabbath") uning boshqa qo'shiqlariga ham tushib qolardi.
    static func matches(title: String?, artist: String?, duration: Double?,
                        _ playingTitle: String, _ playingArtist: String, _ playingDuration: Int) -> Bool {
        guard let title, let artist, let duration,
              abs(duration - Double(playingDuration)) <= durationTolerance else { return false }
        let track = plain(withoutBrackets(title))
        let singer = plain(artist.components(separatedBy: CharacterSet(charactersIn: ",&;")).first ?? "")
        guard !track.isEmpty, !singer.isEmpty, plain(playingTitle + playingArtist).contains(singer) else { return false }
        let whole = withoutBrackets(cleaned(playingTitle))
        if plain(whole) == track { return true }
        let parts = whole.split(separator: #/\s+[-–—|]\s+|:\s+/#).map { plain(String($0)) }
        return track != singer && parts.contains(track)
    }

    /// "(feat. ...)" kabi izohlar bir manbada bor, boshqasida yo'q.
    private static func withoutBrackets(_ text: String) -> String {
        let short = text.replacingOccurrences(of: #"\s*[(\[][^)\]]*[)\]]"#, with: "", options: .regularExpression)
        return short.isEmpty ? text : short
    }

    /// Solishtirish uchun: faqat harf va raqamlar, kichik harfda, diakritikasiz.
    private static func plain(_ text: String) -> String {
        String(cleaned(text).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber })
    }

    /// LRC: "[01:23.45]matn". Bitta matn oldida bir nechta vaqt bo'lishi mumkin; [ar:...] kabi belgilar o'tkaziladi.
    static func parse(_ lrc: String) -> [Line] {
        var lines: [Line] = []
        for row in lrc.split(whereSeparator: \.isNewline) {
            var rest = row[...]
            var times: [Double] = []
            while let stamp = rest.prefixMatch(of: #/\s*\[(\d+):(\d+(?:[.:]\d+)?)\]/#) {
                let seconds = Double(stamp.2.replacingOccurrences(of: ":", with: ".")) ?? 0
                times.append((Double(stamp.1) ?? 0) * 60 + seconds)
                rest = rest[stamp.range.upperBound...]
            }
            let text = rest.trimmingCharacters(in: .whitespaces)
            lines += times.map { Line(time: $0, text: text) }
        }
        return lines.sorted { $0.time < $1.time }
    }
}

extension Lyrics {
    /// Bir harfga shuncha vaqt: qatordan keyingi uzoq cholg'uda ikkinchi bo'lak kechikib chiqmasin.
    private static let secondsPerCharacter = 0.1

    /// Yopiq island ostiga sig'maydigan qatorlarni so'z chegarasidan bo'laklarga ajratadi. Bo'lak vaqti
    /// qatorning kuylanish vaqtidan uzunligiga qarab olinadi. Yugurma satr emas: u doim chizib turishni talab qilardi.
    static func split(_ lines: [Line], fits: (String) -> Bool) -> [Line] {
        lines.enumerated().flatMap { index, line -> [Line] in
            guard !fits(line.text) else { return [line] }
            var parts: [String] = []
            for word in line.text.split(separator: " ") {
                if let last = parts.last, fits(last + " " + word) {
                    parts[parts.count - 1] = last + " " + word
                } else {
                    parts.append(String(word))
                }
            }
            let next = index + 1 < lines.count ? lines[index + 1].time : .infinity
            let sung = min(next - line.time, Double(line.text.count) * secondsPerCharacter)
            var before = 0
            return parts.map { part in
                defer { before += part.count + 1 }
                return Line(time: line.time + sung * Double(before) / Double(line.text.count), text: part)
            }
        }
    }
}

/// Hozir kuylanayotgan qator raqami (-1 - hali boshlanmagan). Ekran faqat qator almashganda yangilanadi: vaqtlari
/// oldindan ma'lum.
struct LyricsClock<Content: View>: View {
    @ObservedObject var player: Player
    let lines: [Lyrics.Line]
    @ViewBuilder let content: (Int) -> Content

    var body: some View {
        let now = Date()
        let position = player.position(at: now) + LyricsSection.lead
        let changes = lines.filter { $0.time > position }.map { now.addingTimeInterval($0.time - position) }
        TimelineView(.explicit([now] + changes)) { ctx in
            // 0.01: aynan almashish lahzasida yaxlitlash xatosi eski qatorni qoldirmasin.
            let position = player.position(at: ctx.date) + LyricsSection.lead + 0.01
            content(lines.lastIndex { $0.time <= position } ?? -1)
        }
    }
}

/// Yopiq island ostidagi bitta qator.
struct LyricsLine: View {
    @ObservedObject var player: Player
    let width: CGFloat
    @ObservedObject private var lyrics = Lyrics.shared
    private static let font = NSFont.systemFont(ofSize: 11.5, weight: .medium)

    var body: some View {
        if case .found(let all) = lyrics.state {
            let lines = Lyrics.split(all) {
                ($0 as NSString).size(withAttributes: [.font: Self.font]).width <= width
            }
            LyricsClock(player: player, lines: lines) { index in
                Text(LyricsSection.text(lines, index))
                    .font(Font(Self.font))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .id(index)
                    .transition(.opacity)
                    .frame(width: width, height: Island.lyricsLine)
                    .animation(.easeOut(duration: 0.2), value: index)
            }
            .allowsHitTesting(false)
        }
    }
}

/// Pleyer ostidagi matn: hozirgi qator (uzuni ikki qatorga bo'linadi) va keyingisi.
/// Balandligi doim Island.lyricsHeight: qator almashganda island o'lchami o'zgarmaydi.
struct LyricsSection: View {
    @ObservedObject var player: Player
    @ObservedObject private var lyrics = Lyrics.shared
    /// Ko'z qatorni kuylanishidan sal oldin o'qib ulgursin.
    static let lead = 0.2

    var body: some View {
        Group {
            switch lyrics.state {
            case .loading: note("...")
            case .missing: note(L.lyricsMissing)
            case .failed: note(L.lyricsFailed)
            case .found(let lines):
                LyricsLines(player: player, lines: lines)
            }
        }
        .frame(height: Island.lyricsHeight)
    }

    /// Birinchi qatorgacha va cholg'u joylarida nota belgisi turadi.
    static func text(_ lines: [Lyrics.Line], _ index: Int) -> String {
        guard lines.indices.contains(index), !lines[index].text.isEmpty else { return "♪" }
        return lines[index].text
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(.white.opacity(0.45))
            .lineLimit(1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Hozirgi va keyingi qator: ochiq island'da va (kattaroq shriftda) qulf ekranida.
struct LyricsLines: View {
    @ObservedObject var player: Player
    let lines: [Lyrics.Line]
    var size: CGFloat = 13

    var body: some View {
        LyricsClock(player: player, lines: lines) { index in
            VStack(spacing: 4) {
                Text(LyricsSection.text(lines, index))
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                if index + 1 < lines.count {
                    Text(LyricsSection.text(lines, index + 1))
                        .font(.system(size: size - 1.5))
                        .foregroundStyle(.white.opacity(0.45))
                        .lineLimit(1)
                }
            }
            .multilineTextAlignment(.center)
            .id(index)
            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 8)),
                                    removal: .opacity.combined(with: .offset(y: -8))))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeOut(duration: 0.25), value: index)
        }
    }
}
