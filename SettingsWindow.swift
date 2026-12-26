import AppKit
import Combine
import ServiceManagement
import SwiftUI

/// Oynada qaysi bo'lim ochiq. Modul o'z joyini ochishni so'rashi mumkin (IslandModule.openSettings).
final class SettingsRoute: ObservableObject {
    enum Section: CaseIterable { case general, music, pages, menuBar, about }

    @Published var section = Section.general
    /// Ro'yxat shu modulgacha suriladi.
    @Published var module: String?
}

/// Hamma sozlamalar alohida oynada: notch'dan boshqarish faqat tez-tez kerak bo'ladiganlar uchun qulay.
final class SettingsWindowController {
    private static let frameName = "settings"
    private let player: Player
    private let island: Island
    private let route = SettingsRoute()
    private var window: NSWindow?
    private var closing: AnyCancellable?

    init(player: Player, island: Island) {
        self.player = player
        self.island = island
    }

    func show(module: IslandModule? = nil) {
        if let module {
            route.section = .pages
            route.module = module.id
        }
        let window = self.window ?? make()
        self.window = window
        AppWindow.present(window)
    }

    private func make() -> NSWindow {
        let window = AppWindow.make(width: SettingsWindow.size.width) { [weak self] in self?.window?.close() } content: { _ in
            SettingsWindow(player: player, island: island, route: route)
        }
        window.title = L.settings
        window.styleMask.insert(.resizable)
        window.isMovableByWindowBackground = false // aks holda sahifani sudrash oynani suradi
        // Qaysi Space'da so'ralgan bo'lsa, o'sha yerda chiqadi (to'liq ekrandagi ilova ustida ham).
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.setContentSize(SettingsWindow.size)
        window.center()
        window.setFrameAutosaveName(Self.frameName)
        // Yopilgan oyna xotirada qolsa, ko'rinmasa ham har o'zgarishda qayta chizilaverardi.
        closing = NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: window)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.window = nil }
        return window
    }
}

/// Menyu satri ko'rinmaydigan ilovada ham klaviatura yorliqlari menyudan olinadi: ⌘, ⌘W va matn maydonlarida ⌘C, ⌘V.
/// ⌘Q yo'q: oynani yopmoqchi bo'lgan odam island'ni ham o'chirib qo'ymasin.
enum AppMenu {
    private static var settings: MenuAction?

    static func install(showSettings: @escaping () -> Void) {
        let action = MenuAction(showSettings)
        settings = action // NSMenuItem target'ni ushlab turmaydi
        let open = NSMenuItem(title: "Settings", action: #selector(MenuAction.run), keyEquivalent: ",")
        open.target = action
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]

        let main = NSMenu()
        add("NowBar", [open], to: main)
        add("Edit", [
            NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"),
            redo,
            NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"),
            NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
            NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"),
            NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"),
        ], to: main)
        add("Window", [NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")], to: main)
        NSApp.mainMenu = main
    }

    private static func add(_ title: String, _ items: [NSMenuItem], to main: NSMenu) {
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        let item = NSMenuItem()
        item.submenu = menu
        main.addItem(item)
    }
}

struct SettingsWindow: View {
    static let size = CGSize(width: 720, height: 520)
    private static let sidebar: CGFloat = 210

    @ObservedObject var player: Player
    @ObservedObject var island: Island
    @ObservedObject var route: SettingsRoute
    @ObservedObject private var language = Language.shared
    @ObservedObject private var lyrics = Lyrics.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        HStack(spacing: 0) {
            List(selection: Binding(get: { route.section }, set: { if let new = $0 { route.section = new } })) {
                ForEach(SettingsRoute.Section.allCases, id: \.self) { section in
                    HStack(spacing: 8) {
                        SettingsIcon(symbol: section.symbol, color: section.color)
                        Text(section.title)
                    }
                    .padding(.vertical, 2)
                }
            }
            .listStyle(.sidebar)
            .frame(width: Self.sidebar)

            Divider().ignoresSafeArea()

            VStack(alignment: .leading, spacing: 0) {
                Text(route.section.title)
                    .font(.system(size: 20, weight: .bold))
                    .padding(.horizontal, 20)
                    .padding(.bottom, 4)
                switch route.section {
                case .general: general
                case .music: music
                case .pages: ModuleList(modules: island.modules, route: route)
                case .menuBar: PinSettings(island: island)
                case .about: about
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        // Chegaralarni oyna ham shu yerdan oladi. Eng torida ham modul sozlamalariga island sahifasi kengligi (356) qoladi.
        .frame(minWidth: 680, idealWidth: Self.size.width, maxWidth: 900,
               minHeight: 420, idealHeight: Self.size.height, maxHeight: 900)
        // Login item Tizim sozlamalarida ham o'zgarishi mumkin.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    private var general: some View {
        Form {
            Section {
                Toggle(L.launchAtLogin, isOn: Binding(get: { launchAtLogin }, set: { on in
                    try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                    launchAtLogin = SMAppService.mainApp.status == .enabled // macOS rad etsa, tugma yolg'on ko'rsatmasin
                }))
                Toggle(L.hideInFullScreen, isOn: $island.hideInFullScreen)
            }
            Section {
                Picker(selection: $island.display) {
                    ForEach(DisplayChoice.allCases, id: \.self) { Text($0.title).tag($0) }
                } label: {
                    Text(L.display)
                    Text(L.displayNote)
                }
            }
            Section {
                ShortcutSettings(island: island)
            }
            Section {
                Picker(L.language, selection: $language.choice) {
                    ForEach(Language.Choice.allCases, id: \.self) { Text(L.name(of: $0)).tag($0) }
                }
            }
            Section {
                Toggle(isOn: $island.autoUpdate) {
                    Text(L.autoUpdate)
                    Text(L.autoUpdateNote)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private var music: some View {
        Form {
            Section {
                Picker(L.color, selection: $player.useAlbumColor) {
                    Text(L.albumColor).tag(true)
                    Text(L.appColor).tag(false)
                }
                .pickerStyle(.segmented)
            }
            Section {
                Picker(L.lyrics, selection: Binding(get: { lyrics.mode }, set: { lyrics.setMode($0) })) {
                    Text(L.lyricsOff).tag(Lyrics.Mode.off)
                    Text(L.lyricsOpen).tag(Lyrics.Mode.open)
                    Text(L.lyricsAlways).tag(Lyrics.Mode.always)
                }
                .pickerStyle(.segmented)
            } footer: {
                // Yoqishdan oldin ham ko'rinadi: nima yuborilishi yashirin qolmasin.
                SettingsNote(text: lyrics.mode == .always ? L.lyricsAlwaysNote : L.lyricsNote)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    /// Donat sahifasi. nil - qator ko'rinmaydi: https://taps.so/insmooniac hali pul qabul qilmaydi, yoqilgach shu yerga yoziladi.
    private static let donation: URL? = nil

    private var about: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("NowBar").font(.system(size: 15, weight: .semibold))
                        Text(L.version(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L.checkUpdates) { island.checkForUpdates() }
                }
            }
            Section {
                LabeledContent(L.feedback) { Button(L.write) { island.showFeedback() } }
                LabeledContent(L.guide) { Button(L.open) { island.showGuide() } }
            }
            if let donation = Self.donation {
                Section {
                    LabeledContent {
                        Button(L.open) { NSWorkspace.shared.open(donation) }
                    } label: {
                        HStack(spacing: 10) {
                            if let icon = NSImage(named: "taps-icon") {
                                Image(nsImage: icon).resizable().interpolation(.high).frame(width: 24, height: 24).clipShape(Circle())
                            }
                            Text(L.donate)
                        }
                    }
                }
            }
            Section {
                LabeledContent(L.quitNote) { Button(L.quit) { NSApp.terminate(nil) } }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

extension SettingsRoute.Section {
    var title: String {
        switch self {
        case .general: return L.general
        case .music: return L.music
        case .pages: return L.pagesAndFeatures
        case .menuBar: return L.pinMenuBar
        case .about: return L.about
        }
    }

    fileprivate var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .music: return "music.note"
        case .pages: return "square.grid.2x2.fill"
        case .menuBar: return "menubar.rectangle"
        case .about: return "info.circle.fill"
        }
    }

    fileprivate var color: Color {
        switch self {
        case .general, .about: return .gray
        case .music: return .pink
        case .pages: return .blue
        case .menuBar: return .indigo
        }
    }
}

/// Tizim sozlamalaridagi kabi rangli kvadratcha ichidagi belgi.
private struct SettingsIcon: View {
    static let side: CGFloat = 22
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: Self.side, height: Self.side)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

struct SettingsNote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11.5)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Sahifalar tartibi va hamma modullar. Form emas, List: faqat unda qatorni sudrab joyini almashtirsa bo'ladi.
private struct ModuleList: View {
    private static let handle: CGFloat = 14
    private static let gap: CGFloat = 10
    @ObservedObject var modules: Modules
    @ObservedObject private var language = Language.shared
    @ObservedObject var route: SettingsRoute

    /// Sahifasi bor modullar va musiqa. O'chirilgani ham joyini saqlaydi.
    private var pages: [String] {
        modules.pageOrder.filter { id in
            id == Modules.player || modules[id].map { $0.isAvailable && $0.pageHeight != nil } == true
        }
    }

    @ViewBuilder var body: some View {
        let pages = pages
        let others = modules.all.filter { $0.isAvailable && $0.pageHeight == nil }
        SettingsNote(text: L.pagesNote).padding(.horizontal, 20).padding(.bottom, 6)
        ScrollViewReader { proxy in
            List {
                Section {
                    ForEach(pages, id: \.self) { id in
                        row(id)
                            .contextMenu {
                                Button(L.moveUp) { move(id, -1) }.disabled(id == pages.first)
                                Button(L.moveDown) { move(id, 1) }.disabled(id == pages.last)
                            }
                    }
                    .onMove { from, to in
                        var visible = pages
                        visible.move(fromOffsets: from, toOffset: to)
                        save(visible)
                    }
                }
                if !others.isEmpty {
                    Section(L.extras) { ForEach(others) { row($0.id) } }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .onAppear { scroll(proxy) }
            .onChange(of: route.module) { scroll(proxy) }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        guard let id = route.module else { return }
        route.module = nil
        // Birinchi surishda balandliklar hali taxminiy: ro'yxat yetib bormaydi, qatorlar o'lchangach takrorlanadi.
        for delay in [0, 0.15] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { proxy.scrollTo(id, anchor: .top) }
        }
    }

    private func save(_ visible: [String]) { modules.pageOrder = Modules.reorder(modules.pageOrder, visible: visible) }

    private func move(_ id: String, _ step: Int) {
        var visible = pages
        guard let index = visible.firstIndex(of: id), visible.indices.contains(index + step) else { return }
        visible.swapAt(index, index + step)
        save(visible)
    }

    private func row(_ id: String) -> some View {
        let module = modules[id]
        let page: Island.Page = module == nil ? .player : .module(id)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: Self.gap) {
                // Tutqich joyi sahifasizlarda ham qoladi: belgilar bir ustunda tursin.
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.tertiary)
                    .frame(width: Self.handle)
                    .opacity(module == nil || module?.pageHeight != nil ? 1 : 0)
                SettingsIcon(symbol: module?.symbol ?? page.symbol, color: module?.isOn == false ? .gray.opacity(0.5) : .blue)
                Text(module?.title ?? page.title).font(.system(size: 13))
                Spacer()
                if let module {
                    Toggle(module.title, isOn: Binding(get: { module.isOn }, set: { module.isOn = $0 }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
            }
            .frame(minHeight: 26)
            if let module, module.isOn, let settings = module.settings {
                settings
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, Self.handle + SettingsIcon.side + 2 * Self.gap) // modul nomi ostida
                    .padding(.bottom, 4)
            }
        }
        .padding(.vertical, 3)
        .id(id)
    }
}

extension L {
    static var more: String { t("Yana", "Ещё", "More") }
    static var allSettings: String { t("Barcha sozlamalar", "Все настройки", "All settings") }
    static var openSettings: String { t("Sozlamalarni ochish", "Открыть настройки", "Open settings") }
    static var general: String { t("Umumiy", "Основные", "General") }
    static var pagesAndFeatures: String { t("Sahifa va funksiyalar", "Страницы и функции", "Pages and features") }
    static var about: String { t("NowBar haqida", "О NowBar", "About") }
    static var autoUpdateNote: String {
        t("Yangi versiya fonda yuklanadi va nima o'zgargani ko'rsatiladi. Keyinga qoldirsangiz, NowBar yopilganda o'rnatiladi.",
          "Новая версия загружается в фоне, и NowBar показывает, что изменилось. Если отложить, она установится при выходе.",
          "New versions download in the background and NowBar shows what changed. If you postpone one, it installs when NowBar quits.")
    }
    static var pagesNote: String {
        t("Sahifalar tartibini sudrab o'zgartiring. Birinchilari notch yonida turadi, sig'maganlari ⋯ ichida.",
          "Перетащите, чтобы изменить порядок. Первые страницы стоят у выреза, остальные - под ⋯.",
          "Drag to change the order. The first pages sit beside the notch, the rest are under ⋯.")
    }
    static var moveUp: String { t("Yuqoriga", "Выше", "Move up") }
    static var moveDown: String { t("Pastga", "Ниже", "Move down") }
    static func version(_ number: String) -> String { t("Versiya \(number)", "Версия \(number)", "Version \(number)") }
    static var checkUpdates: String { t("Yangilanishni tekshirish", "Проверить обновления", "Check for updates") }
    static var write: String { t("Yozish", "Написать", "Write") }
    static var open: String { t("Ochish", "Открыть", "Open") }
    static var donate: String { t("NowBar'ni qo'llab-quvvatlash", "Поддержать NowBar", "Support NowBar") }
    static var quitNote: String { t("NowBar'ni to'xtatish", "Завершить NowBar", "Quit NowBar") }
    /// Til nomi doim o'z tilida: boshqa tilni bilmagan odam ham topsin.
    static func name(of choice: Language.Choice) -> String {
        switch choice {
        case .auto: return t("Avto (macOS tili)", "Авто (язык macOS)", "Auto (macOS language)")
        case .uz: return "O'zbekcha"
        case .ru: return "Русский"
        case .en: return "English"
        }
    }
}
