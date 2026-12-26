import Foundation

/// Interfeys tili. "Avto" - macOS tili: o'zbekcha, ruscha, boshqa hamma til uchun inglizcha (en-UZ - o'zbekcha).
final class Language: ObservableObject {
    enum Choice: String, CaseIterable { case auto, uz, ru, en }

    static let shared = Language()
    private static let key = "language"

    @Published var choice: Choice {
        didSet { UserDefaults.standard.set(choice.rawValue, forKey: Self.key) }
    }

    private init() {
        choice = UserDefaults.standard.string(forKey: Self.key).flatMap(Choice.init) ?? .auto
    }

    /// Hozir ishlatiladigan til (hech qachon `.auto` emas).
    var current: Choice { choice == .auto ? Self.system(Locale.preferredLanguages) : choice }

    static func system(_ preferred: [String]) -> Choice {
        for language in preferred {
            if language.hasPrefix("uz") { return .uz }
            if language.hasPrefix("ru") { return .ru }
            // en-UZ: tizim inglizcha, mintaqa O'zbekiston. Bunday Mac'lar ko'p, ular uchun o'zbekcha qoladi.
            if language.hasPrefix("en") { return language.hasSuffix("-UZ") ? .uz : .en }
        }
        return .en
    }
}

/// Ilovadagi barcha matnlar. Yangi matn shu yerga (modul matnlari modul fayliga, `extension L`) uchala tilda
/// qo'shiladi: bittasi yetishmasa, kod yig'ilmaydi.
enum L {
    static func t(_ uz: String, _ ru: String, _ en: String) -> String {
        switch Language.shared.current {
        case .ru: return ru
        case .en: return en
        case .uz, .auto: return uz
        }
    }

    // Island
    static var nothingPlaying: String { t("Hech narsa qo'yilmagan", "Ничего не играет", "Nothing is playing") }
    static var playSomething: String {
        t("Istalgan pleyerda musiqa qo'ying", "Включите музыку в любом плеере", "Play music in any player")
    }
    static var shuffle: String { t("Aralash", "Перемешать", "Shuffle") }
    static var repeatMode: String { t("Takrorlash", "Повтор", "Repeat") }
    static var volume: String { t("Ovoz", "Громкость", "Volume") }
    static var mute: String { t("Ovozni o'chirish", "Выключить звук", "Mute") }
    static var output: String { t("Ovoz chiqishi", "Вывод звука", "Sound output") }

    static var lyrics: String { t("Qo'shiq matni", "Текст песни", "Lyrics") }
    static var lyricsMissing: String {
        t("Bu qo'shiqning matni topilmadi", "Текст этой песни не найден", "No lyrics found for this song")
    }
    static var lyricsFailed: String { t("Matnni yuklab bo'lmadi", "Не удалось загрузить текст", "Could not load the lyrics") }

    // Taymer va batareya
    static var timer: String { t("Taymer", "Таймер", "Timer") }
    static var focus: String { t("Fokus", "Фокус", "Focus") }
    static var rest: String { t("Tanaffus", "Перерыв", "Break") }
    static var focusDone: String { t("Fokus tugadi, dam oling", "Фокус окончен, отдохните", "Focus is over, take a break") }
    static var restDone: String { t("Tanaffus tugadi", "Перерыв окончен", "Break is over") }
    static var reset: String { t("Boshidan", "Сбросить", "Reset") }
    static var skip: String { t("O'tkazib yuborish", "Пропустить", "Skip") }
    static var keepAwake: String {
        t("Mac uxlamasin (qopqoq yopilsa baribir uxlaydi)", "Не давать Mac уснуть (при закрытой крышке уснёт)",
          "Keep the Mac awake (it still sleeps with the lid closed)")
    }
    static var charging: String { t("Zaryadlagich ulandi", "Зарядка подключена", "Charger connected") }
    static var batteryLow: String { t("Batareya kam qoldi", "Низкий заряд", "Battery is low") }

    // Sozlamalar
    static var extras: String { t("Qo'shimcha", "Ещё", "Extras") }
    static var battery: String { t("Batareya", "Батарея", "Battery") }
    static var settings: String { t("Sozlamalar", "Настройки", "Settings") }
    /// Interfeys tilidagi hafta kuni va sana: "shanba, 26-dekabr".
    static func day(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: Language.shared.current.rawValue)
        format.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        return format.string(from: date)
    }
    static func greeting(_ date: Date) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 5..<12: return t("Xayrli tong", "Доброе утро", "Good morning")
        case 12..<18: return t("Xayrli kun", "Добрый день", "Good afternoon")
        default: return t("Xayrli kech", "Добрый вечер", "Good evening")
        }
    }
    static var home: String { t("Bosh sahifa", "Главная", "Home") }
    static var music: String { t("Musiqa", "Музыка", "Music") }
    static var color: String { t("Rang", "Цвет", "Color") }
    static var albumColor: String { t("Albomga mos", "Из обложки", "Album art") }
    static var appColor: String { t("Ilova rangi", "Цвет плеера", "Player app") }
    static var lyricsOff: String { t("O'chiq", "Выкл", "Off") }
    static var lyricsOpen: String { t("Ochganda", "В окне", "When open") }
    static var lyricsAlways: String { t("Doim", "Всегда", "Always") }
    static var lyricsAlwaysNote: String {
        t("Har qo'shiq nomi, ijrochisi, davomiyligi onlayn xizmatga ketadi",
          "Название, артист и длина каждой песни уходят в онлайн-сервис",
          "Sends title, artist and length of every song to an online service")
    }
    static var lyricsNote: String {
        t("Nomi, ijrochisi va davomiyligi onlayn matn xizmatiga yuboriladi",
          "Название, артист и длительность уходят в онлайн-сервис текстов",
          "Sends the title, artist and length to an online lyrics service")
    }
    static var launchAtLogin: String {
        t("Kompyuter yonganda ishga tushsin", "Запускать при включении", "Start at login")
    }
    static var hideInFullScreen: String {
        t("To'liq ekranda yashirilsin", "Скрывать в полном экране", "Hide in full screen")
    }
    static var autoUpdate: String { t("Avtomatik yangilansin", "Скачивать обновления", "Download updates") }
    static var language: String { t("Til", "Язык", "Language") }
    static var feedback: String { t("Fikr bildirish", "Отзыв", "Feedback") }
    static var guide: String { t("Qo'llanma", "Инструкция", "Guide") }
    static var quit: String { t("Chiqish", "Выйти", "Quit") }

    // Xush kelibsiz
    static var welcomeTitle: String { t("NowBar'ga xush kelibsiz", "Добро пожаловать в NowBar", "Welcome to NowBar") }
    static var welcomeText: String {
        t("Hozir qo'yilgan musiqa endi doim ko'z oldingizda - notch atrofida.",
          "Музыка, которая сейчас играет, всегда перед глазами - вокруг выреза экрана.",
          "What's playing is now always in sight - right around the notch.")
    }
    static var stepPlay: String { t("Musiqa qo'ying", "Включите музыку", "Play some music") }
    static var stepPlayText: String {
        t("Spotify, Yandex Music, YouTube yoki istalgan pleyerda. Island o'zi paydo bo'ladi.",
          "В Spotify, Яндекс Музыке, YouTube или любом другом плеере. Остров появится сам.",
          "In Spotify, Yandex Music, YouTube or any other player. The island appears by itself.")
    }
    static var stepHover: String { t("Notch'ga olib boring", "Наведите на вырез", "Point at the notch") }
    static var stepHoverText: String {
        t("Sichqonchani kamera tomonga olib borsangiz pleyer ochiladi.",
          "Подведите курсор к камере, и откроется плеер.",
          "Move the cursor to the camera and the player opens.")
    }
    static var stepSettings: String {
        t("Sozlamalar ⚙ tugmasida", "Настройки за кнопкой ⚙", "Settings are behind ⚙")
    }
    static var stepSettingsText: String {
        t("U ochilgan island'da, musiqa yo'q paytda ham. Barcha sozlamalar oynasi NowBar'ni qayta ochsangiz ham chiqadi.",
          "Она в открытом острове, даже когда музыка не играет. Окно со всеми настройками появится и при повторном запуске NowBar.",
          "It's in the open island, even when nothing is playing. Opening NowBar again also shows the window with all settings.")
    }
    static var start: String { t("Boshlash", "Начать", "Get started") }

    // Fikr bildirish
    static var feedbackText: String {
        t("Xato, taklif yoki istalgan fikr - to'g'ridan-to'g'ri NowBar ishlab chiquvchisiga boradi.",
          "Ошибка, идея или любой отзыв - сообщение придёт прямо разработчику NowBar.",
          "A bug, an idea or anything else - it goes straight to the NowBar developer.")
    }
    static var bug: String { t("Xato", "Ошибка", "Bug") }
    static var idea: String { t("Taklif", "Идея", "Idea") }
    static var other: String { t("Boshqa", "Другое", "Other") }
    static var bugHint: String {
        t("Nima bo'ldi va qachon? Masalan: Yandex Music'da qo'shiq nomi chiqmayapti.",
          "Что случилось и когда? Например: в Яндекс Музыке не видно названия песни.",
          "What happened and when? For example: the song title is missing in Yandex Music.")
    }
    static var ideaHint: String {
        t("Nima qo'shilsa yoki o'zgarsa yaxshi bo'lardi?", "Что стоит добавить или изменить?", "What should be added or changed?")
    }
    static var otherHint: String { t("Fikringizni yozing...", "Напишите ваш отзыв...", "Write your message...") }
    static var contact: String {
        t("Aloqa uchun: Telegram yoki email (ixtiyoriy)", "Для связи: Telegram или email (необязательно)",
          "Contact: Telegram or email (optional)")
    }
    static var includeDiagnostics: String {
        t("Texnik ma'lumot qo'shilsin (xatoni tezroq topishga yordam beradi)",
          "Добавить технические данные (помогут быстрее найти ошибку)",
          "Include technical details (helps find the problem faster)")
    }
    static var cancel: String { t("Bekor qilish", "Отмена", "Cancel") }
    static var send: String { t("Yuborish", "Отправить", "Send") }
    static var sending: String { t("Yuborilmoqda...", "Отправка...", "Sending...") }
    static var sent: String { t("Rahmat! Xabaringiz yetkazildi", "Спасибо! Сообщение доставлено", "Thank you! Message delivered") }
    static var tooManyMessages: String {
        t("Juda ko'p xabar. Birozdan keyin urinib ko'ring.", "Слишком много сообщений. Попробуйте позже.",
          "Too many messages. Please try again later.")
    }
    static func sendFailed(_ code: Int) -> String {
        t("Yuborib bo'lmadi (\(code))", "Не удалось отправить (\(code))", "Could not send (\(code))")
    }
    static var offline: String {
        t("Internet bilan muammo. Qayta urinib ko'ring.", "Проблема с интернетом. Попробуйте ещё раз.",
          "Connection problem. Please try again.")
    }

    // Applications'ga ko'chirish
    static var moveTitle: String {
        t("NowBar Applications papkasiga ko'chirilsinmi?", "Переместить NowBar в папку «Программы»?",
          "Move NowBar to the Applications folder?")
    }
    static var moveText: String {
        t("Hozir NowBar vaqtinchalik joydan ochilgan: bu yerdan u yangilana olmaydi va kompyuter yonganda o'zi ishga tushmaydi.",
          "Сейчас NowBar открыт из временного места: отсюда он не может обновляться и запускаться при включении.",
          "NowBar is running from a temporary place. From there it cannot update or start at login.")
    }
    static var move: String { t("Ko'chirish", "Переместить", "Move") }
    static var notNow: String { t("Hozir emas", "Не сейчас", "Not now") }
    static var moveFailed: String { t("Ko'chirib bo'lmadi", "Не удалось переместить", "Could not move NowBar") }
    static var moveFailedText: String {
        t("NowBar'ni Finder'da Applications papkasiga o'zingiz sudrab qo'ying.",
          "Перетащите NowBar в папку «Программы» в Finder сами.",
          "Please drag NowBar to the Applications folder in Finder yourself.")
    }

    // Yangilanish
    static func updateReady(_ version: String) -> String {
        t("NowBar \(version) tayyor", "NowBar \(version) готов к установке", "NowBar \(version) is ready")
    }
    static func currentVersion(_ version: String) -> String {
        t("Sizdagi versiya: \(version)", "Ваша версия: \(version)", "Your version: \(version)")
    }
    static var notesOnGitHub: String {
        t("O'zgarishlar ro'yxati GitHub'da.", "Список изменений - на GitHub.", "See GitHub for the list of changes.")
    }
    static var viewOnGitHub: String { t("GitHub'da ko'rish", "Открыть на GitHub", "View on GitHub") }
    static var laterNote: String {
        t("Keyinroq tanlansa, yangilanish NowBar yopilganda o'rnatiladi.",
          "Если выбрать «Позже», обновление установится при закрытии NowBar.",
          "If you choose Later, the update installs when NowBar quits.")
    }
    static var later: String { t("Keyinroq", "Позже", "Later") }
    static var installNow: String { t("Hozir o'rnatish", "Установить сейчас", "Install now") }
}
