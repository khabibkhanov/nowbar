import AppKit
import ServiceManagement
import SwiftUI

/// Birinchi ishga tushishda (va menyudagi "Qo'llanma"dan) ochiladigan xush kelibsiz oynasi.
final class WelcomeController {
    static let shownKey = "welcomeShown"
    /// 2.0 dan: funksiyalarni tanlash qadami ko'rsatilgan. 1.x dan yangilanganlarga u bir marta taklif qilinadi.
    static let featuresKey = "featuresShown"
    private var window: NSWindow?

    static var wasShown: Bool { UserDefaults.standard.bool(forKey: shownKey) }

    func showIfNeeded() {
        if !Self.wasShown {
            show()
        } else if !UserDefaults.standard.bool(forKey: Self.featuresKey) {
            show(.features)
        }
    }

    func show(_ step: WelcomeView.Step = .hello) {
        // Yopilgan oyna qayta ochilsa birinchi qadamdan boshlansin.
        if window?.isVisible != true {
            window = AppWindow.make(width: WelcomeView.width) { [weak self] in self?.window?.close() } content: { close in
                WelcomeView(first: step, onDone: close)
            }
        }
        UserDefaults.standard.set(true, forKey: Self.shownKey)
        UserDefaults.standard.set(true, forKey: Self.featuresKey)
        if let window { AppWindow.present(window) }
    }
}

struct WelcomeView: View {
    enum Step: Int, CaseIterable { case hello, features, finish }

    /// `.features` - 1.x dan yangilangan foydalanuvchi: tanishtirish qadami kerak emas.
    let first: Step
    var modules = Modules.shared
    var onDone: () -> Void
    /// Ochiq namunaviy island soyasi bilan sig'adi.
    static let width = Island.expandedWidth + 60
    /// Hamma qadamlar bir xil: oyna sakramaydi, tugmalar joyida turadi.
    static let height: CGFloat = 600

    @State private var step: Step
    @StateObject private var player = Player()
    @StateObject private var island = Island(modules: Modules([]))
    @ObservedObject private var language = Language.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    init(first: Step = .hello, step: Step? = nil, onDone: @escaping () -> Void) {
        self.first = first
        self.onDone = onDone
        _step = State(initialValue: step ?? first)
    }

    var body: some View {
        VStack(spacing: 0) {
            switch step {
            case .hello: hello
            case .features: features
            case .finish: finish
            }
            Spacer(minLength: 0)
            buttons
        }
        .frame(width: Self.width, height: Self.height)
        .ignoresSafeArea() // demo sahna sarlavha ostigacha: oyna tugmalari soxta menu bar ustida turadi
        .onAppear {
            player.showDemo()
            island.hasTrack = true
            island.visible = true
        }
    }

    private var stage: some View {
        DemoStage(player: player, island: island)
            .frame(height: 200) // ochiq island (32 + 128) va soyasi sig'adi
    }

    private var hello: some View {
        VStack(spacing: 0) {
            stage
            VStack(alignment: .leading, spacing: 20) {
                title(L.welcomeTitle, L.welcomeText)
                VStack(alignment: .leading, spacing: 16) {
                    step("music.note", L.stepPlay,
                         L.stepPlayText)
                    step("cursorarrow.motionlines", L.stepHover,
                         L.stepHoverText)
                    step("gearshape", L.stepSettings,
                         L.stepSettingsText)
                }
            }
            .padding(28)
        }
    }

    private var features: some View {
        VStack(alignment: .leading, spacing: 18) {
            title(first == .features ? L.featuresNew : L.featuresTitle, L.featuresText)
            FeatureChoice(modules: modules, accent: player.accent)
        }
        .padding(28)
        .padding(.top, 16) // oyna tugmalari
    }

    private var finish: some View {
        VStack(spacing: 0) {
            stage
            VStack(alignment: .leading, spacing: 20) {
                title(L.readyTitle, L.readyText)
                Divider().opacity(0.5)
                WelcomeShortcut()
                Divider().opacity(0.5)
                Toggle(L.launchAtLogin, isOn: $launchAtLogin)
                    .toggleStyle(.switch)
                    .onChange(of: launchAtLogin) { _, on in
                        try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                    }
            }
            .padding(28)
        }
    }

    private var steps: [Step] { Step.allCases.filter { $0.rawValue >= first.rawValue } }

    private var buttons: some View {
        HStack(spacing: 14) {
            if step == first {
                Button(L.skip, action: onDone).buttonStyle(.plain).foregroundStyle(.secondary)
            } else {
                Button(L.back) { move(-1) }.buttonStyle(.plain).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 6) {
                ForEach(steps, id: \.self) {
                    Circle().fill(.white.opacity($0 == step ? 0.8 : 0.2)).frame(width: 6, height: 6)
                }
            }
            .accessibilityHidden(true)
            Spacer()
            Button { step == .finish ? onDone() : move(1) } label: {
                Text(step == .finish ? L.start : L.next)
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 120)
                    .frame(height: 30)
            }
            .buttonStyle(.borderedProminent)
            .tint(player.accent.opacity(0.9))
            .foregroundStyle(.black)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 24)
    }

    private func move(_ by: Int) { step = Step(rawValue: step.rawValue + by) ?? step }

    private func title(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 24, weight: .bold))
            Text(text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func step(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(player.accent)
                .frame(width: 34, height: 34)
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Hamma funksiyalar bitta ko'rinishda. Hozirgi holat ko'rsatiladi va darhol o'zgaradi: yangilangan foydalanuvchining
/// tanlovlari joyida qoladi. macOS ruxsatini hech qaysisi yoqilgan zahoti so'ramaydi, uni o'z sahifasi so'raydi.
struct FeatureChoice: View {
    @ObservedObject var modules: Modules
    var accent: Color
    @ObservedObject private var lyrics = Lyrics.shared
    /// O'chirib qayta yoqilsa avvalgi tanlov ("Doim") qaytadi.
    @State private var lyricsMode = Lyrics.Mode.open

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 20, alignment: .top), GridItem(.flexible(), alignment: .top)],
                  alignment: .leading, spacing: 14) {
            ForEach(modules.all.filter(\.isAvailable)) { module in
                row(module.symbol, module.title, module.summary,
                    Binding(get: { module.isOn }, set: { module.isOn = $0 }))
            }
            row("quote.bubble", L.lyrics, L.lyricsSummary,
                Binding(get: { lyrics.enabled }, set: { isOn in
                    if !isOn { lyricsMode = lyrics.mode }
                    lyrics.setMode(isOn ? lyricsMode : .off)
                }))
        }
    }

    private func row(_ symbol: String, _ title: String, _ text: String, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isOn.wrappedValue ? accent : .secondary)
                    .frame(width: 20, height: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Text(text).font(.system(size: 11)).foregroundStyle(.secondary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
        }
        .toggleStyle(.switch)
        .controlSize(.mini)
    }
}

/// Oxirgi qadam: birikmani shu yerda ko'rish, almashtirish yoki o'chirish mumkin.
private struct WelcomeShortcut: View {
    @ObservedObject private var shortcut = Shortcut.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Toggle(L.shortcut, isOn: Binding(get: { shortcut.isOn }, set: { shortcut.set(on: $0) })).toggleStyle(.switch)
                if shortcut.isOn { ShortcutRecorder() }
            }
            Text(shortcut.problem.map(L.shortcutProblem) ?? L.shortcutNote)
                .font(.system(size: 12)).foregroundStyle(shortcut.problem == nil ? .secondary : Color.orange)
        }
    }
}

extension L {
    static var next: String { t("Davom etish", "Далее", "Continue") }
    static var back: String { t("Orqaga", "Назад", "Back") }
    static var featuresTitle: String { t("Nimalar kerak?", "Что вам нужно?", "What do you need?") }
    static var featuresNew: String { t("NowBar endi faqat musiqa emas", "NowBar теперь не только музыка", "NowBar is more than music now") }
    static var featuresText: String {
        t("Keraklisini yoqing. Keyin sozlamalardan istalgan payt o'zgartirasiz.",
          "Включите нужное. Потом всё можно изменить в настройках.",
          "Turn on what you need. You can change it any time in settings.")
    }
    static var lyricsSummary: String {
        t("Pleyer ostida qo'shiq matni. Qo'shiq nomi onlayn xizmatga ketadi",
          "Текст под плеером. Название песни уходит в онлайн-сервис",
          "Lyrics under the player. The song title goes to an online service")
    }
    static var readyTitle: String { t("Hammasi tayyor", "Всё готово", "You're all set") }
    static var readyText: String {
        t("Sichqonchani notch'ga olib boring yoki tezkor tugmani bosing.",
          "Наведите курсор на вырез или нажмите быструю клавишу.",
          "Point at the notch or press the shortcut.")
    }
}

/// Ekran tepasining kichik nusxasi: fon, menu bar va o'z-o'zidan ochilib-yopiladigan island.
struct DemoStage: View {
    @ObservedObject var player: Player
    @ObservedObject var island: Island
    var animated = true

    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.32, green: 0.27, blue: 0.55), Color(red: 0.12, green: 0.1, blue: 0.22)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            // Notch'siz ekranda qora kapsula ko'rinishi uchun menyu satri ochroq.
            Rectangle().fill(island.floating ? .white.opacity(0.3) : .black.opacity(0.85))
                .frame(height: island.menuBar ?? island.notch.height)
            IslandView(player: player, island: island)
                .allowsHitTesting(false) // demo: tugmalar haqiqiy pleyerni boshqarmasin
        }
        .clipped()
        .task {
            guard animated else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2.6))
                island.expanded.toggle()
            }
        }
    }
}
