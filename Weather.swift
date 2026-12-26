import AppKit
import SwiftUI

/// Tanlangan shahar ob-havosi (Open-Meteo). Joylashuv so'ralmaydi: shaharni foydalanuvchi o'zi yozadi.
/// Xizmatga qidiruv maydoniga yozilgan matn, keyin esa faqat shahar koordinatasi va vaqt mintaqasi ketadi.
final class Weather: ObservableObject {
    struct City: Codable, Equatable, Identifiable {
        let id: Int
        var name: String
        let admin1: String?
        let country: String?
        let latitude: Double
        let longitude: Double
        let timezone: String?
        /// GeoNames turi: PPL... - aholi punkti. Aeroport, tuman va davlatlar kerak emas.
        var feature_code: String?

        var zone: TimeZone { timezone.flatMap(TimeZone.init(identifier:)) ?? .current }
        /// Bir xil nomli shaharlarni ajratish uchun: "Toshkent Shahri, O'zbekiston".
        var region: String {
            [admin1 == name ? nil : admin1, country].compactMap { $0 }.joined(separator: ", ")
        }
    }

    /// Bitta payt: hozir, soat yoki kun.
    struct Point: Equatable, Identifiable {
        let time: Date
        let temperature: Double
        let code: Int
        var isDay = true
        /// Kunlik past harorat (faqat kunlarda).
        var low: Double?
        var id: Date { time }
    }

    /// Server javobi: harorat doim °C, shamol km/soat. O'lchov birligi faqat ko'rsatishda almashadi.
    struct Forecast: Codable {
        struct Current: Codable {
            let temperature_2m: Double
            let apparent_temperature: Double
            let relative_humidity_2m: Double
            let wind_speed_10m: Double
            let weather_code: Int
            let is_day: Int
        }

        /// Oxirgi soatlar uchun qiymat hali hisoblanmagan bo'lishi mumkin: null butun javobni buzmasin.
        struct Hourly: Codable {
            let time: [Double]
            let temperature_2m: [Double?]
            let weather_code: [Int?]
            let is_day: [Int?]
        }

        struct Daily: Codable {
            let time: [Double]
            let weather_code: [Int?]
            let temperature_2m_max: [Double?]
            let temperature_2m_min: [Double?]
        }

        let current: Current
        let hourly: Hourly
        let daily: Daily

        var hours: [Point] {
            hourly.time.indices.compactMap { i in
                guard let temperature = hourly.temperature_2m[safe: i] ?? nil,
                      let code = hourly.weather_code[safe: i] ?? nil else { return nil }
                return Point(time: Date(timeIntervalSince1970: hourly.time[i]), temperature: temperature, code: code,
                             isDay: (hourly.is_day[safe: i] ?? nil) != 0)
            }
        }

        var days: [Point] {
            daily.time.indices.compactMap { i in
                guard let high = daily.temperature_2m_max[safe: i] ?? nil,
                      let low = daily.temperature_2m_min[safe: i] ?? nil,
                      let code = daily.weather_code[safe: i] ?? nil else { return nil }
                return Point(time: Date(timeIntervalSince1970: daily.time[i]), temperature: high, code: code, low: low)
            }
        }
    }

    /// Diskdagi nusxa: ilova qayta ochilganda va internet yo'q paytda ko'rinadi.
    struct Snapshot: Codable {
        let city: Int
        let fetched: Date
        let forecast: Forecast

        /// Yangi javobda o'lchangan qiymat, eskirganida shu soat uchun prognoz. Prognoz ham tugagan bo'lsa nil:
        /// kechagi harorat "hozir" deb ko'rsatilmaydi.
        func now(at date: Date) -> Point? {
            if isFresh(at: date) {
                let now = forecast.current
                return Point(time: fetched, temperature: now.temperature_2m, code: now.weather_code, isDay: now.is_day != 0)
            }
            return forecast.hours.last { $0.time <= date && date.timeIntervalSince($0.time) < 3600 }
        }

        func isFresh(at date: Date) -> Bool { (0..<3600).contains(date.timeIntervalSince(fetched)) }

        func hours(after date: Date) -> [Point] { forecast.hours.filter { $0.time > date } }

        /// Bugundan boshlab: kun shahar vaqti bilan tugaydi.
        /// Soat o'zgaradigan kunda kun boshi bir soatga suriladi: hafta kuni kunning o'rtasidan olinadi.
        static let noon: TimeInterval = 12 * 3600

        func days(from date: Date, in zone: TimeZone) -> [Point] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let today = calendar.startOfDay(for: date)
            return forecast.days.filter { $0.time + Self.noon >= today + Self.noon / 2 }
        }
    }

    enum Search: Equatable { case idle, loading, found([City]), failed }

    private struct Places: Decodable { let results: [City]? }
    /// Server xatosi: `retryAfter` soniyagacha qayta so'ralmaydi.
    private struct ServerError: Error { let retryAfter: Double }

    static let shared = Weather()
    private static let cityKey = "weatherCity"
    private static let places = "https://geocoding-api.open-meteo.com/v1/"
    private static let api = "https://api.open-meteo.com/v1/forecast"
    private static let maxAge: TimeInterval = 30 * 60
    private static let retryDelay: Double = 60
    /// Har bir harfga so'rov ketmasin.
    private static let typingDelay = Duration.milliseconds(400)
    private static let suggestions = 5

    /// Xizmat bazasida o'zbekcha nomi yo'q yoki xato yozilgan mashhur shaharlar: GeoNames raqami bo'yicha olinadi.
    private static let uzbekNames: KeyValuePairs = [
        "Farg'ona": 1514019, "Termiz": 1215957, "Olmaota": 1526384, "Istanbul": 745044, "Dubay": 292223,
        "Seul": 1835848, "Pekin": 1816670, "Tokio": 1850147, "Nyu-York": 5128581, "Vashington": 4140963,
    ]

    @Published private(set) var city: City?
    @Published private(set) var snapshot: Snapshot?
    /// Oxirgi yangilash muvaffaqiyatsiz tugadi (internet yo'q yoki server xatosi).
    @Published private(set) var failed = false
    @Published private(set) var search = Search.idle

    private let defaults: UserDefaults
    private let file: URL
    private var isDemo = false
    private var refreshTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var retryAt = Date.distantPast

    init(defaults: UserDefaults = .standard,
         folder: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
             .appendingPathComponent(Bundle.main.bundleIdentifier ?? "NowBar")) {
        self.defaults = defaults
        file = folder.appendingPathComponent("weather.json")
        city = defaults.data(forKey: Self.cityKey).flatMap { try? JSONDecoder().decode(City.self, from: $0) }
    }

    /// Diskdagi nusxa faqat modul yoqilganda o'qiladi.
    func start() {
        guard let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode(Snapshot.self, from: data), saved.city == city?.id else { return }
        snapshot = saved
    }

    func stop() {
        refreshTask?.cancel()
        refreshTask = nil
        find("")
    }

    func select(_ new: City?) {
        find("")
        guard new != city else { return }
        refreshTask?.cancel()
        refreshTask = nil
        city = new
        snapshot = nil
        failed = false
        retryAt = .distantPast
        defaults.set(new.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.cityKey)
        if new == nil { try? FileManager.default.removeItem(at: file) }
        refresh()
    }

    /// Sahifa yoki bosh sahifa ochilganda chaqiriladi, taymer yo'q: yopiq island tarmoqqa chiqmaydi.
    /// `force` - "Qayta urinish" tugmasi.
    func refresh(force: Bool = false) {
        guard !isDemo, let city, refreshTask == nil else { return }
        let now = Date()
        if let snapshot, (0..<Self.maxAge).contains(now.timeIntervalSince(snapshot.fetched)) { return }
        guard force || now >= retryAt else { return }
        failed = false
        refreshTask = Task { @MainActor [weak self] in
            do {
                let forecast = try await Self.forecast(for: city)
                guard !Task.isCancelled, let self else { return }
                self.refreshTask = nil
                let new = Snapshot(city: city.id, fetched: Date(), forecast: forecast)
                self.snapshot = new
                self.save(new)
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.refreshTask = nil
                self.retryAt = Date().addingTimeInterval((error as? ServerError)?.retryAfter ?? Self.retryDelay)
                self.failed = true
            }
        }
    }

    private func save(_ snapshot: Snapshot) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(snapshot).write(to: file, options: .atomic)
    }

    // MARK: City search

    func find(_ text: String) {
        searchTask?.cancel()
        let query = text.trimmingCharacters(in: .whitespaces)
        // Xizmat bitta harfga javob bermaydi.
        guard query.count > 1 else {
            search = .idle
            return
        }
        search = .loading
        searchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.typingDelay)
            guard !Task.isCancelled else { return }
            do {
                let found = try await Self.cities(query, language: Language.shared.current)
                guard !Task.isCancelled else { return }
                self?.search = .found(found)
            } catch {
                guard !Task.isCancelled else { return }
                self?.search = .failed
            }
        }
    }

    static func cities(_ query: String, language: Language.Choice) async throws -> [City] {
        // Xizmat faqat so'ralgan tildagi va inglizcha nomlardan qidiradi: kirillcha matn ruscha so'raladi.
        let ui = language.rawValue
        let typed = query.range(of: #"\p{Cyrillic}"#, options: .regularExpression) != nil ? "ru" : ui
        async let special = place(knownCity(query), language: ui)
        let places: Places = try await request(places + "search", [
            "name": query, "count": "10", "language": typed, "format": "json",
        ])
        let found = clean([await special].compactMap { $0 } + (places.results ?? []))
        return (typed == ui ? found : await translated(found, language: ui)).map { corrected($0, language: ui) }
    }

    /// Ruscha topilgan shaharlar interfeys tilida ko'rsatiladi. Tarjimasi kelmagani topilgan nomida qoladi.
    private static func translated(_ found: [City], language: String) async -> [City] {
        await withTaskGroup(of: (Int, City).self) { group in
            for (index, city) in found.enumerated() {
                group.addTask { (index, await place(city.id, language: language) ?? city) }
            }
            var cities = found
            for await (index, city) in group { cities[index] = city }
            return cities
        }
    }

    /// Topilmasa oddiy qidiruv natijasi yetadi, xato ko'rsatilmaydi.
    private static func place(_ id: Int?, language: String) async -> City? {
        guard let id else { return nil }
        return try? await request(places + "get", ["id": String(id), "language": language])
    }

    /// Yozilayotgan matn shu ro'yxatdagi nomning boshimi ("farg" - Farg'ona).
    static func knownCity(_ query: String) -> Int? {
        let typed = plain(query)
        return typed.count > 2 ? uzbekNames.first { plain($0.key).hasPrefix(typed) }?.value : nil
    }

    /// Faqat aholi punktlari, takrorsiz.
    static func clean(_ found: [City]) -> [City] {
        var seen = Set<Int>()
        return Array(found.filter { ($0.feature_code ?? "").hasPrefix("PPL") && seen.insert($0.id).inserted }.prefix(suggestions))
    }

    /// O'zbekcha nomi xizmatda xato yozilgan shahar to'g'rilanadi.
    private static func corrected(_ city: City, language: String) -> City {
        var city = city
        if language == "uz", let name = uzbekNames.first(where: { $0.value == city.id })?.key { city.name = name }
        return city
    }

    /// Solishtirish uchun: faqat harflar, kichik harfda (o' va oʻ, tire farq qilmasin).
    private static func plain(_ text: String) -> String {
        String(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .filter { $0.isLetter && $0 != "ʻ" && $0 != "ʼ" })
    }

    // MARK: Requests

    static func forecast(for city: City) async throws -> Forecast {
        try await request(api, [
            "latitude": String(city.latitude), "longitude": String(city.longitude),
            "current": "temperature_2m,apparent_temperature,relative_humidity_2m,wind_speed_10m,weather_code,is_day",
            "hourly": "temperature_2m,weather_code,is_day",
            "daily": "weather_code,temperature_2m_max,temperature_2m_min",
            // Kun chegarasi shahar vaqti bilan hisoblanadi.
            "timezone": city.zone.identifier, "timeformat": "unixtime", "forecast_days": "7",
        ])
    }

    private static func request<T: Decodable>(_ address: String, _ query: [String: String]) async throws -> T {
        var url = URLComponents(string: address)!
        url.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        // URLComponents "+" ni o'zgartirmaydi, server esa uni bo'sh joy deb o'qiydi.
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        let (data, response) = try await Lyrics.session.data(from: url.url!)
        let http = response as? HTTPURLResponse
        guard http?.statusCode == 200 else {
            throw ServerError(retryAfter: http?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? retryDelay)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    // MARK: Demo

    /// Dizaynni tekshirish rasmlari uchun namunaviy ob-havo. Sozlamalarga va diskka yozilmaydi.
    func showDemo() {
        isDemo = true
        let zone = TimeZone(identifier: "Asia/Tashkent")!
        city = City(id: 1512569, name: L.t("Toshkent", "Ташкент", "Tashkent"), admin1: nil,
                    country: L.t("O'zbekiston", "Узбекистан", "Uzbekistan"),
                    latitude: 41.26, longitude: 69.22, timezone: zone.identifier)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let today = calendar.startOfDay(for: Date()).timeIntervalSince1970
        let hours = Array(0..<48)
        let codes = [2, 3, 61, 80, 3, 2, 0, 0]
        snapshot = Snapshot(city: 1512569, fetched: Date(), forecast: Forecast(
            current: .init(temperature_2m: 12.3, apparent_temperature: 9.4, relative_humidity_2m: 48,
                           wind_speed_10m: 11, weather_code: 2, is_day: 1),
            hourly: .init(time: hours.map { today + Double($0) * 3600 },
                          temperature_2m: hours.map { 9 - 6 * cos(Double($0 - 3) / 12 * .pi) },
                          weather_code: hours.map { codes[$0 % codes.count] },
                          is_day: hours.map { (7..<18).contains($0 % 24) ? 1 : 0 }),
            daily: .init(time: (0..<7).map { today + Double($0) * 86400 },
                         weather_code: [2, 61, 3, 71, 0, 95, 45],
                         temperature_2m_max: [14, 11, 8, -2, 4, 9, 12],
                         temperature_2m_min: [3, 5, -1, -11, -6, 1, 4])))
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// WMO ob-havo kodlari (Open-Meteo weather_code): belgi va nom.
enum WeatherCode {
    static func symbol(_ code: Int, isDay: Bool = true) -> String {
        switch code {
        case 0, 1: return isDay ? "sun.max.fill" : "moon.stars.fill"
        case 2: return isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51, 53, 55: return "cloud.drizzle.fill"
        case 56, 57, 66, 67: return "cloud.sleet.fill"
        case 61, 63: return "cloud.rain.fill"
        case 80, 81: return isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill"
        case 65, 82: return "cloud.heavyrain.fill"
        case 71, 73, 75, 77, 85, 86: return "cloud.snow.fill"
        case 95, 96, 97, 99: return "cloud.bolt.rain.fill"
        default: return "cloud.fill"
        }
    }

    static func title(_ code: Int) -> String {
        switch code {
        case 0, 1: return L.t("Ochiq", "Ясно", "Clear")
        case 2: return L.t("Biroz bulutli", "Местами облачно", "Partly cloudy")
        case 45, 48: return L.t("Tuman", "Туман", "Fog")
        case 51, 53, 55: return L.t("Mayda yomg'ir", "Морось", "Drizzle")
        case 56, 57, 66, 67: return L.t("Muzli yomg'ir", "Ледяной дождь", "Freezing rain")
        case 61, 63: return L.t("Yomg'ir", "Дождь", "Rain")
        case 80, 81: return L.t("Qisqa yomg'ir", "Ливень", "Showers")
        case 65, 82: return L.t("Kuchli yomg'ir", "Сильный дождь", "Heavy rain")
        case 71, 73, 75, 77, 85, 86: return L.t("Qor", "Снег", "Snow")
        case 95, 96, 97, 99: return L.t("Momaqaldiroq", "Гроза", "Thunderstorm")
        default: return L.t("Bulutli", "Облачно", "Cloudy")
        }
    }
}

/// Birliklar macOS sozlamasidan (Language & Region): alohida tanlov kerak emas.
enum WeatherFormat {
    static func temperature(_ celsius: Double, unit: UnitTemperature = UnitTemperature(forLocale: .current, usage: .weather)) -> String {
        let value = Measurement(value: celsius, unit: UnitTemperature.celsius).converted(to: unit).value
        return "\(Int(value.rounded()))°"
    }

    static func wind(_ kmh: Double, unit: UnitSpeed = UnitSpeed(forLocale: .current, usage: .wind)) -> String {
        Measurement(value: kmh, unit: UnitSpeed.kilometersPerHour).converted(to: unit)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0)))
                .locale(Locale(identifier: Language.shared.current.rawValue)))
    }

    /// Shahar vaqtidagi soat; 12 yoki 24 soatlik ko'rinish - Mac'dagidek.
    static func hour(_ date: Date, _ zone: TimeZone) -> String {
        var style = Date.FormatStyle.dateTime.hour()
        style.timeZone = zone
        return date.formatted(style)
    }

    static func weekday(_ date: Date, _ zone: TimeZone) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: Language.shared.current.rawValue)
        format.timeZone = zone
        format.setLocalizedDateFormatFromTemplate("EEE")
        return format.string(from: date)
    }
}

final class WeatherModule: IslandModule {
    private let weather = Weather.shared

    // Hozir, gap, soatlar, gap, kunlar, manba qatori.
    static let now: CGFloat = 42
    static let gap: CGFloat = 8
    static let card: CGFloat = 58
    static let footer: CGFloat = 16
    static let height = now + 2 * (gap + card) + footer

    init() { super.init(id: "weather", symbol: "cloud.sun.fill", defaultOn: false) }

    override var title: String { L.weather }
    override var summary: String {
        L.t("Tanlangan shahar ob-havosi. Shahar nomi onlayn xizmatga ketadi",
            "Погода в выбранном городе. Город уходит в онлайн-сервис",
            "Weather for your city. The city goes to an online service")
    }
    override func start() { weather.start() }
    override func stop() { weather.stop() }

    override var pageHeight: CGFloat? { Self.height }
    override func page(accent: Color) -> AnyView { AnyView(WeatherPage()) }
    override var settings: AnyView? { AnyView(WeatherSettings(module: self)) }
    override var glance: AnyView? { AnyView(WeatherGlance()) }
    override func showDemo() { weather.showDemo() }
}

/// Bosh sahifadagi ob-havo qatori. Boshqa qatorlar bilan bir xil o'lchamda.
struct WeatherGlance: View {
    @ObservedObject private var weather = Weather.shared
    @ObservedObject private var language = Language.shared

    var body: some View {
        let now = weather.snapshot?.now(at: Date())
        HStack(spacing: 10) {
            Image(systemName: now.map { WeatherCode.symbol($0.code, isDay: $0.isDay) } ?? "cloud.sun.fill")
                .font(.system(size: 16))
                .symbolRenderingMode(now == nil ? .monochrome : .multicolor)
                .foregroundStyle(.white.opacity(now == nil ? 0.6 : 0.85))
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text([now.map { WeatherFormat.temperature($0.temperature) }, weather.city?.name ?? L.weather]
                    .compactMap { $0 }.joined(separator: " "))
                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                Text(detail(now)).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
            }
            .lineLimit(1)
        }
        .onAppear { weather.refresh() }
        .accessibilityElement(children: .combine)
    }

    private func detail(_ now: Weather.Point?) -> String {
        if let now { return WeatherCode.title(now.code) }
        if weather.city == nil { return L.chooseCity }
        return weather.failed ? L.weatherFailed : L.weatherLoading
    }
}

/// Ob-havo sahifasi. Balandliklar WeatherModule formulasiga 1:1 mos.
struct WeatherPage: View {
    @ObservedObject private var weather = Weather.shared
    @ObservedObject private var language = Language.shared
    private static let hours = 8
    private static let days = 6

    var body: some View {
        Group {
            let date = Date()
            if let city = weather.city {
                if let snapshot = weather.snapshot, let now = snapshot.now(at: date) {
                    content(city, snapshot, now, date)
                } else if weather.failed {
                    state("wifi.slash", city.name, L.weatherFailed) {
                        IslandPill(title: L.retry, symbol: "arrow.clockwise") { weather.refresh(force: true) }
                    }
                } else {
                    state("cloud.sun.fill", city.name, L.weatherLoading) { EmptyView() }
                }
            } else {
                state("mappin.and.ellipse", L.chooseCity, L.chooseCityHint) {
                    IslandPill(title: L.openSettings, symbol: "gearshape") { Modules.shared["weather"]?.openSettings() }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { weather.refresh() }
    }

    private func state<Action: View>(_ symbol: String, _ title: String, _ text: String,
                                     @ViewBuilder action: () -> Action) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 24)).foregroundStyle(.white.opacity(0.6)).frame(height: 32)
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
            Text(text).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
                .multilineTextAlignment(.center).lineLimit(2).padding(.bottom, 4)
            action()
        }
    }

    private func content(_ city: Weather.City, _ snapshot: Weather.Snapshot, _ now: Weather.Point, _ date: Date) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                icon(now, size: 26).frame(width: 36)
                Text(WeatherFormat.temperature(now.temperature))
                    .font(.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                    .fixedSize()
                VStack(alignment: .leading, spacing: 2) {
                    Text(city.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    Text(WeatherCode.title(now.code)).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
                }
                // Uzun shahar nomi o'ngdagi qiymatlar yonida kesilmasin.
                .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                // O'lchangan qiymatlar: javob eskirgan bo'lsa ko'rsatilmaydi.
                if snapshot.isFresh(at: date) { details(snapshot.forecast.current) }
            }
            .lineLimit(1)
            .frame(height: WeatherModule.now)

            Color.clear.frame(height: WeatherModule.gap)

            card(snapshot.hours(after: date).prefix(Self.hours)) { hour in
                Text(WeatherFormat.hour(hour.time, city.zone)).foregroundStyle(.white.opacity(0.55))
                icon(hour, size: 13).frame(height: 16)
                Text(WeatherFormat.temperature(hour.temperature)).foregroundStyle(.white)
            }

            Color.clear.frame(height: WeatherModule.gap)

            card(snapshot.days(from: date, in: city.zone).prefix(Self.days)) { day in
                Text(WeatherFormat.weekday(day.time + Weather.Snapshot.noon, city.zone)).foregroundStyle(.white.opacity(0.55))
                icon(day, size: 13).frame(height: 16)
                HStack(spacing: 4) {
                    Text(WeatherFormat.temperature(day.temperature)).foregroundStyle(.white)
                    Text(WeatherFormat.temperature(day.low ?? day.temperature)).foregroundStyle(.white.opacity(0.45))
                }
            }

            HStack {
                Text(status(snapshot))
                Spacer()
                // Open-Meteo litsenziyasi (CC BY 4.0) ma'lumot ko'rsatilgan joyda havola qo'yishni talab qiladi.
                Button("Open-Meteo.com") { NSWorkspace.shared.open(URL(string: "https://open-meteo.com/")!) }
                    .buttonStyle(.plain)
            }
            .font(.system(size: 9.5))
            .foregroundStyle(.white.opacity(0.35))
            .frame(height: WeatherModule.footer, alignment: .bottom)
        }
    }

    private func details(_ now: Weather.Forecast.Current) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(L.feelsLike + " " + WeatherFormat.temperature(now.apparent_temperature))
            HStack(spacing: 3) {
                Image(systemName: "wind").accessibilityLabel(L.wind)
                Text(WeatherFormat.wind(now.wind_speed_10m))
                Image(systemName: "humidity").padding(.leading, 4).accessibilityLabel(L.humidity)
                Text("\(Int(now.relative_humidity_2m.rounded()))%")
            }
        }
        .font(.system(size: 11).monospacedDigit())
        .foregroundStyle(.white.opacity(0.55))
        .fixedSize()
    }

    /// Vaqt - foydalanuvchining o'z vaqti: "yangilandi 14:20".
    private func status(_ snapshot: Weather.Snapshot) -> String {
        let day = Calendar.current.isDateInToday(snapshot.fetched)
        let time = snapshot.fetched.formatted(day ? .dateTime.hour().minute() : .dateTime.day().month(.twoDigits).hour().minute())
        return (weather.failed ? L.weatherStale : L.weatherUpdated) + " " + time
    }

    private func icon(_ point: Weather.Point, size: CGFloat) -> some View {
        Image(systemName: WeatherCode.symbol(point.code, isDay: point.isDay))
            .font(.system(size: size))
            .symbolRenderingMode(.multicolor)
            .foregroundStyle(.white.opacity(0.85))
            .accessibilityLabel(WeatherCode.title(point.code))
    }

    private func card<Column: View>(_ points: ArraySlice<Weather.Point>,
                                    @ViewBuilder column: @escaping (Weather.Point) -> Column) -> some View {
        HStack(spacing: 0) {
            ForEach(points) { point in
                VStack(spacing: 3) { column(point) }
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 4)
        .frame(height: WeatherModule.card)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: Island.coverRadius, style: .continuous))
    }
}

/// Sozlamalar oynasidagi shahar qidiruvi. Modul yoqiq paytda modul nomi ostida turadi.
struct WeatherSettings: View {
    @ObservedObject var module: WeatherModule
    @ObservedObject private var weather = Weather.shared
    @ObservedObject private var language = Language.shared
    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let city = weather.city {
                HStack(spacing: 8) {
                    Image(systemName: "mappin.circle.fill").foregroundStyle(.secondary)
                    place(city)
                    Spacer(minLength: 8)
                    Button { weather.select(nil) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help(L.removeCity)
                        .accessibilityLabel(L.removeCity)
                }
            }

            TextField(weather.city == nil ? L.citySearch : L.changeCity, text: $query)
                .textFieldStyle(.roundedBorder)
                .onChange(of: query) { _, text in weather.find(text) }
                .onSubmit { if case .found(let cities) = weather.search, let first = cities.first { choose(first) } }

            switch weather.search {
            case .idle: EmptyView()
            case .loading: note(L.searching)
            case .failed: note(L.citySearchFailed)
            case .found(let cities) where cities.isEmpty: note(L.cityMissing)
            case .found(let cities):
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(cities) { city in
                        Button { choose(city) } label: {
                            place(city)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                note(L.weatherNote)
                note("[Open-Meteo.com](https://open-meteo.com/) ([CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)), [GeoNames](https://www.geonames.org/)")
            }
        }
        .font(.system(size: 12))
        // Modul o'chiq bo'lsa yozilgan matn ham tarmoqqa ketmaydi.
        .disabled(!module.isOn)
    }

    private func choose(_ city: Weather.City) {
        query = ""
        weather.select(city)
    }

    private func place(_ city: Weather.City) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(city.name)
            if !city.region.isEmpty { Text(city.region).font(.system(size: 11)).foregroundStyle(.secondary) }
        }
        .lineLimit(1)
    }

    private func note(_ text: String) -> some View {
        Text(LocalizedStringKey(text))
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension L {
    static var weather: String { t("Ob-havo", "Погода", "Weather") }
    static var chooseCity: String { t("Shaharni tanlang", "Выберите город", "Choose a city") }
    static var chooseCityHint: String {
        t("NowBar sozlamalarida, Ob-havo bo'limida", "В настройках NowBar, раздел «Погода»", "In NowBar settings, under Weather")
    }
    static var citySearch: String { t("Shahar nomi", "Название города", "City name") }
    static var changeCity: String { t("Boshqa shahar", "Другой город", "Another city") }
    static var removeCity: String { t("Shaharni olib tashlash", "Убрать город", "Remove the city") }
    static var searching: String { t("Qidirilmoqda...", "Поиск...", "Searching...") }
    static var cityMissing: String {
        t("Topilmadi. Inglizcha nomini yozib ko'ring", "Не найдено. Попробуйте английское название",
          "Nothing found. Try the English name")
    }
    static var citySearchFailed: String {
        t("Qidirib bo'lmadi. Internetni tekshiring", "Поиск не удался. Проверьте интернет",
          "The search failed. Check your internet connection")
    }
    static var weatherNote: String {
        t("Yozgan shahringiz nomi va uning joylashuvi onlayn ob-havo xizmatiga yuboriladi. Mac'ingiz joylashuvi so'ralmaydi.",
          "Введённый город и его координаты отправляются в онлайн-сервис погоды. Местоположение Mac не запрашивается.",
          "The city you type and its coordinates are sent to an online weather service. Your Mac's location is never requested.")
    }
    static var weatherLoading: String { t("Yuklanmoqda...", "Загрузка...", "Loading...") }
    static var weatherFailed: String { t("Ob-havoni yuklab bo'lmadi", "Не удалось загрузить погоду", "Could not load the weather") }
    static var retry: String { t("Qayta urinish", "Повторить", "Try again") }
    static var weatherUpdated: String { t("Yangilandi:", "Обновлено:", "Updated") }
    static var weatherStale: String { t("Yangilab bo'lmadi, oxirgisi:", "Не обновилось, данные от", "Could not update, last data from") }
    static var feelsLike: String { t("Seziladi", "Ощущается", "Feels like") }
    static var wind: String { t("Shamol", "Ветер", "Wind") }
    static var humidity: String { t("Namlik", "Влажность", "Humidity") }
}
