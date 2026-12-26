import Combine
import SwiftUI

/// Hozir davom etayotgan narsa: bosh sahifada qator, yopiq island'da o'ng qanotda belgi bo'lib turadi.
struct Activity {
    /// Muhimligi, birinchisi eng muhim. `waiting` - foydalanuvchi javobini kutyapti.
    enum Level: Int { case waiting, timer, status }

    let level: Level
    /// 28x28 belgi (bosh sahifadagi qator).
    let icon: AnyView
    let title: String
    let text: AnyView
    /// Qatorning o'ng chetidagi tugmalar.
    let trailing: AnyView
    /// Yopiq island'ning o'ng qanoti, Island.coverSmall o'lchamda.
    let wing: AnyView
}

/// O'zi ochilib, bir necha soniyadan keyin yopiladigan xabar.
struct Notice {
    var symbol = ""
    var tint = Color.white
    var title = ""
    var text = ""
    var duration: TimeInterval = 4
    /// Xabar o'rniga shu modulning sahifasi ochiladi.
    var page: String?
    /// Kursor island ustida yoki island to'liq ekranda yashirin bo'lsa, xabar yo'qolmaydi: imkon bo'lishi bilan chiqadi.
    var waits = false
    /// Kutib turgan paytda ishi bitgan bo'lishi mumkin (javob berildi, tadbir boshlandi): unda chiqmaydi.
    var isCurrent: () -> Bool = { true }
}

/// Island'dagi bitta qo'shimcha funksiya. Yangi funksiya: alohida faylda shu klassdan voris va `Modules.all` da bir qator.
/// Island, sozlamalar va bosh sahifa modulni faqat shu yerdagi xossalar orqali biladi.
class IslandModule: ObservableObject, Identifiable {
    /// UserDefaults kaliti va sahifa nomi: reliz chiqqandan keyin o'zgartirilmaydi.
    let id: String
    let symbol: String
    private let defaultOn: Bool
    private var key: String { "module." + id }

    /// Faqat o'z Mac'ida ishlaydigan, ruxsat so'ramaydigan modul sukut bo'yicha yoqiq bo'lishi mumkin. Tarmoqqa
    /// chiqadigan, ruxsat so'raydigan yoki boshqa ilovaning sozlamasini o'zgartiradigani - doim o'chiq.
    init(id: String, symbol: String, defaultOn: Bool) {
        self.id = id
        self.symbol = symbol
        self.defaultOn = defaultOn
    }

    var title: String { "" }
    /// Bir qatorli izoh: birinchi ochilish oynasida funksiya nima qilishi (ruxsat yoki tarmoq kerak bo'lsa shu ham) aytiladi.
    var summary: String { "" }
    /// Bu Mac'da ishlaydimi (masalan, batareyasi bormi). false bo'lsa sozlamalarda ham ko'rinmaydi.
    var isAvailable: Bool { true }

    /// Yoqilganda (ilova ochilganda ham) va o'chirilganda chaqiriladi.
    func start() {}
    func stop() {}

    /// Hozir faol bo'lsa. O'zgarganda modul `objectWillChange` yuborishi shart.
    var activity: Activity? { nil }

    /// Sahifa balandligi, notch'siz: Island o'lchamlaridan hisoblanadi. nil - sahifasi yo'q (faqat xabar yoki qator).
    var pageHeight: CGFloat? { nil }
    /// Sahifa mazmuni notch ostidan boshlanadi: bo'sh joyni, yon chekkani va o'lchamni Island beradi.
    func page(accent: Color) -> AnyView { AnyView(EmptyView()) }
    /// Modulning o'z sozlamalari (sozlamalar oynasida modul nomi ostida). nil - faqat yoqish tugmasi.
    var settings: AnyView? { nil }

    /// Bosh sahifadagi oddiy qatorning ichi (masalan, ob-havo): faol narsalardan keyin turadi, yopiq island'ga
    /// va qaysi sahifa ochilishiga ta'sir qilmaydi. Bosilsa modul sahifasi ochiladi.
    var glance: AnyView? { nil }

    /// Hozir shu modulga (yoki undan) biror narsa sudralyapti: kursor island ustiga kelsa shu modul sahifasi ochiladi,
    /// ketsa tugma bosib turilgan bo'lsa ham island yopiladi. Modul har qadamda `Modules.shared.pointer` yuboradi.
    var isDragging: Bool { false }
    /// Sudrash paytida island egallagan joy (ekran koordinatalarida). Bo'sh - island to'liq ekranda yashirin.
    func dragMoved(over island: NSRect) {}

    /// Menyu satriga qadab qo'ysa bo'ladigan holat (Pins). nil - bunday belgisi yo'q.
    var menuBar: MenuBarStatus? { nil }
    /// `menuBar` o'zgardi, lekin island'ni qayta chizish shart emas (`objectWillChange` ham kuzatiladi).
    let menuBarChange = PassthroughSubject<Void, Never>()
    /// Belgi yoqildi yoki o'chirildi: ma'lumotni faqat sahifasi ochiqda o'lchaydigan modul shunga qarab ishlaydi.
    func menuBarPinned(_ pinned: Bool) {}

    /// Dizaynni tekshirish rasmlari uchun namunaviy holat. Sozlamalarga yozilmaydi, tarmoqqa chiqmaydi.
    func showDemo() {}

    final var isOn: Bool {
        get { isAvailable && (UserDefaults.standard.object(forKey: key) as? Bool ?? defaultOn) }
        set {
            guard newValue != isOn else { return }
            objectWillChange.send()
            UserDefaults.standard.set(newValue, forKey: key)
            newValue ? start() : stop()
        }
    }

    final func post(_ notice: Notice) { Modules.shared.notices.send(notice) }
    /// Sozlamalar oynasini shu modul joyida ochadi.
    final func openSettings() { Modules.shared.showSettings(self) }
}

final class Modules: ObservableObject {
    static let shared = Modules([
        TimerModule(),
        BatteryModule(),
        CalendarModule(),
        HeadphonesModule(),
        LockModule(),
        ClipboardModule(),
        WeatherModule(),
        StatsModule(),
        ShelfModule(),
        NotesModule(),
        AgentsModule(),
    ])

    let all: [IslandModule]
    let notices = PassthroughSubject<Notice, Never>()
    /// Sozlamalar oynasini modul joyida ochish (AppDelegate ulaydi).
    var showSettings: (IslandModule) -> Void = { _ in }
    /// Sudrash paytida oddiy sichqoncha hodisalari kelmasligi mumkin: modul kursorni qayta tekshirishni so'raydi.
    let pointer = PassthroughSubject<Void, Never>()
    private var subscriptions = Set<AnyCancellable>()

    /// Bo'sh ro'yxat - namunaviy island (xush kelibsiz oynasi): haqiqiy taymer u yerda ko'rinmasin.
    init(_ all: [IslandModule]) {
        self.all = all
        for module in all {
            module.objectWillChange
                .sink { [weak self] _ in self?.objectWillChange.send() }
                .store(in: &subscriptions)
        }
    }

    func start() { all.filter(\.isOn).forEach { $0.start() } }
    func stop() { all.filter(\.isOn).forEach { $0.stop() } }

    subscript(id: String) -> IslandModule? { all.first { $0.id == id } }

    var pages: [IslandModule] { all.filter { $0.isOn && $0.pageHeight != nil } }

    /// Bosh sahifada bitta shunday qator bor: ro'yxatdagi birinchisi chiqadi.
    var glance: (module: IslandModule, view: AnyView)? {
        all.lazy.filter(\.isOn).compactMap { module in module.glance.map { (module, $0) } }.first
    }

    /// Faol modullar, eng muhimi birinchi.
    var active: [(module: IslandModule, activity: Activity)] {
        all.enumerated()
            .compactMap { index, module in module.isOn ? module.activity.map { (index, module, $0) } : nil }
            .sorted { ($0.2.level.rawValue, $0.0) < ($1.2.level.rawValue, $1.0) }
            .map { ($0.1, $0.2) }
    }
}
