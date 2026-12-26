import AppKit

/// Island qaysi ekranda turadi. Island bitta: bir vaqtda faqat bitta ekranda.
enum DisplayChoice: String, CaseIterable {
    /// Notch'li ekran, bo'lmasa Mac'ning o'z ekrani, u ham bo'lmasa (qopqoq yopiq) asosiy ekran.
    case automatic
    /// Tizim sozlamalaridagi asosiy ekran.
    case main
    /// Kursor turgan ekran.
    case cursor

    var title: String {
        switch self {
        case .automatic: return L.displayAutomatic
        case .main: return L.displayMain
        case .cursor: return L.displayCursor
        }
    }
}

/// Bitta ekran haqida island'ga kerakli hamma narsa. NSScreen faqat `init(_:)` da o'qiladi, qolgani sof hisob.
struct Display: Equatable {
    let id: CGDirectDisplayID
    let frame: CGRect
    var builtin = false
    /// nil - notch yo'q.
    var notch: CGSize?
    /// Menyu satri balandligi. Satr yashirilgan yoki bu ekranda umuman yo'q bo'lsa ham odatdagi balandlik.
    var menuBar = Self.usualMenuBar

    private static let usualMenuBar: CGFloat = 24

    /// Nuqta shu ekrandami. Yuqori chet ekranga kiradi, pastki chet yo'q: kursor koordinatasi ham shunday
    /// (ekranlar ustma-ust tursa, umumiy chiziq pastdagi ekranniki).
    func contains(_ point: CGPoint) -> Bool { NSMouseInRect(point, frame, false) }

    /// Kursor ekranning eng yuqorisida (menyu satri balandligida).
    func isAtTop(_ point: CGPoint) -> Bool {
        contains(point) && point.y >= frame.maxY - (notch?.height ?? menuBar)
    }

    /// Island ekrani. `displays` ning birinchisi - asosiy ekran (NSScreen.screens tartibi).
    /// Kursor rejimida island turgan ekran joyida bo'lsa o'zgarmaydi: ko'chishni `DisplayFollower` hal qiladi.
    static func pick(_ displays: [Display], _ choice: DisplayChoice, current: CGDirectDisplayID?,
                     mouse: CGPoint) -> Display? {
        switch choice {
        case .automatic: return displays.first { $0.notch != nil } ?? displays.first(where: \.builtin) ?? displays.first
        case .main: return displays.first
        case .cursor:
            return displays.first { $0.id == current } ?? displays.first { $0.contains(mouse) } ?? displays.first
        }
    }

    /// Panel joyi: yuqori chetga yopishgan, o'rtada. Notch'siz oddiy (1x) ekranda yarim nuqta xira chizilardi.
    func panelFrame(_ size: CGSize) -> CGRect {
        let x = frame.midX - size.width / 2
        return CGRect(x: notch == nil ? x.rounded(.down) : x, y: frame.maxY - size.height,
                      width: size.width, height: size.height)
    }
}

extension Display {
    init(_ screen: NSScreen) {
        id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
        frame = screen.frame
        builtin = CGDisplayIsBuiltin(id) != 0
        if screen.safeAreaInsets.top > 0,
           let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            notch = CGSize(width: screen.frame.width - left.width - right.width, height: screen.safeAreaInsets.top)
        }
        let bar = screen.frame.maxY - screen.visibleFrame.maxY
        if bar >= NSStatusBar.system.thickness { menuBar = bar }
    }
}

/// Island boshqa ekranga qachon ko'chadi. Kursor yo'l-yo'lakay o'tgani hisoblanmaydi: u yangi ekranda bir oz turib
/// qolishi kerak. Ekran tepasiga borsa - island'ni izlayapti, deyarli kutilmaydi.
struct DisplayFollower {
    static let dwell: TimeInterval = 1.2
    static let topDwell: TimeInterval = 0.15
    /// Ekran sozlamadan tanlandi: island yopilish animatsiyasi tugashi bilan ko'chadi.
    static let chosenDwell: TimeInterval = 0.4

    private var target: CGDirectDisplayID?
    private var since: TimeInterval = 0

    /// Ko'chishgacha qolgan vaqt: 0 - hozir, nil - ko'chish kerak emas.
    mutating func wait(to target: CGDirectDisplayID?, from current: CGDirectDisplayID, dwell: TimeInterval,
                       now: TimeInterval) -> TimeInterval? {
        guard let target, target != current else { reset(); return nil }
        if target != self.target {
            self.target = target
            since = now
        }
        return max(0, since + dwell - now)
    }

    mutating func reset() { target = nil }
}

extension L {
    static var display: String { t("Ekran", "Экран", "Display") }
    static var displayAutomatic: String { t("Avto", "Авто", "Auto") }
    static var displayMain: String { t("Asosiy", "Основной", "Main") }
    static var displayCursor: String { t("Kursor ortidan", "За курсором", "Follow cursor") }
    static var displayNote: String {
        t("Bir nechta ekran ulanganda. Avto - notch'li ekran",
          "Если подключено несколько экранов. Авто - экран с вырезом",
          "With several displays connected. Auto is the one with the notch")
    }
}
