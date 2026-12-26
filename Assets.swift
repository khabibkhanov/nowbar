import AppKit
import SwiftUI

/// `NowBar --render-assets <papka>`: ilova ikonkasi va sayt rasmlarini namunaviy ma'lumot bilan PNG qilib chizadi.
/// scripts/render-assets.sh chaqiradi; natija repo'ga qo'shiladi.
enum AssetRenderer {
    @MainActor
    static func run(to dir: URL) {
        Equalizer.staticMode = true
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        save(AppIconView(), scale: 1, to: dir.appendingPathComponent("icon-1024.png"))

        let player = Player()
        player.showDemo()
        // Saytga collapsed va expanded ketadi; qolganlari dizaynni tekshirish uchun.
        let states: [(name: String, expanded: Bool, hasTrack: Bool, page: Island.Page, lyrics: Bool, timer: Bool)] = [
            ("collapsed", false, true, .player, false, false),
            ("expanded", true, true, .player, false, false),
            ("lyrics", true, true, .player, true, false),
            ("settings", true, true, .settings, false, false),
            ("idle", true, false, .player, false, false),
            ("lyrics-line", false, true, .player, true, false),
            ("home", true, true, .home, false, true),
            ("home-idle", true, false, .home, false, false),
            ("timer", true, true, .module("timer"), false, true),
            ("timer-collapsed", false, true, .player, false, true),
            ("timer-only", false, false, .player, false, true),
            ("notice", true, true, .notice, false, false),
            ("more", true, true, .more, false, false),
        ]
        for state in states {
            let island = Island()
            island.hasTrack = state.hasTrack
            island.page = state.page
            island.visible = true
            island.expanded = state.expanded
            island.showsLyrics = state.lyrics
            island.showsLyricsLine = state.lyrics
            Lyrics.shared.showDemo(enabled: state.lyrics)
            FocusTimer.shared.showDemo(running: state.timer)
            island.notice = Notice(symbol: "bolt.fill", tint: .green, title: L.charging, text: "92%")
            let height = state.expanded ? island.expandedSize.height + 70 : 120
            let shot = DemoStage(player: player, island: island, animated: false)
                .frame(width: Island.expandedWidth + 80, height: height)
            save(shot, scale: 2, to: dir.appendingPathComponent("island-\(state.name).png"))
        }

        for lyrics in [false, true] {
            Lyrics.shared.showDemo(enabled: lyrics)
            let shot = LockCard(player: player).frame(width: LockCard.panelSize.width, height: LockCard.panelSize.height)
                .background(Color(red: 0.2, green: 0.25, blue: 0.4))
            save(shot, scale: 2, to: dir.appendingPathComponent(lyrics ? "lock-lyrics.png" : "lock.png"))
        }

        // Notch'siz ekran (dizaynni tekshirish uchun): kapsula va karta.
        let floating: [(name: String, expanded: Bool, hasTrack: Bool, page: Island.Page, lyrics: Bool, timer: Bool)] = [
            ("collapsed", false, true, .player, false, false),
            ("lyrics-line", false, true, .player, true, false),
            ("timer-collapsed", false, true, .player, false, true),
            ("timer-only", false, false, .player, false, true),
            ("expanded", true, true, .player, false, false),
            ("home", true, true, .home, false, true),
            ("settings", true, true, .settings, false, false),
            ("idle", true, false, .player, false, false),
            ("notice", true, true, .notice, false, false),
        ]
        for state in floating {
            let island = Island()
            island.fit(Display(id: 0, frame: .zero))
            island.hasTrack = state.hasTrack
            island.page = state.page
            island.visible = true
            island.expanded = state.expanded
            island.showsLyricsLine = state.lyrics
            island.notice = Notice(symbol: "bolt.fill", tint: .green, title: L.charging, text: "92%")
            Lyrics.shared.showDemo(enabled: state.lyrics)
            FocusTimer.shared.showDemo(running: state.timer)
            save(DemoStage(player: player, island: island, animated: false)
                    .frame(width: Island.expandedWidth + 80, height: state.expanded ? island.expandedSize.height + 70 : 120),
                 scale: 2, to: dir.appendingPathComponent("floating-\(state.name).png"))
        }

        // Har bir modul sahifasi: module-<id>.png.
        for module in Modules.shared.all {
            module.showDemo()
            guard module.pageHeight != nil else { continue } // ulangan narsa bo'lmasa ba'zisining sahifasi yo'q
            let island = Island()
            island.hasTrack = true
            island.visible = true
            island.expanded = true
            island.page = .module(module.id)
            save(DemoStage(player: player, island: island, animated: false)
                    .frame(width: Island.expandedWidth + 80, height: island.expandedSize.height + 70),
                 scale: 2, to: dir.appendingPathComponent("module-\(module.id).png"))
        }

        // Sozlamalar oynasi: settings-<bo'lim>.png.
        for section in SettingsRoute.Section.allCases {
            let route = SettingsRoute()
            route.section = section
            saveNative(SettingsWindow(player: player, island: Island(), route: route), size: SettingsWindow.size,
                       to: dir.appendingPathComponent("settings-\(section).png"))
        }

        // Xush kelibsiz oynasi: welcome-<qadam>.png.
        for step in WelcomeView.Step.allCases {
            saveNative(WelcomeView(step: step) {}, size: CGSize(width: WelcomeView.width, height: WelcomeView.height),
                       to: dir.appendingPathComponent("welcome-\(step).png"))
        }

        // Ijtimoiy tarmoq va GitHub ulashish rasmi (og:image, social preview): 1280x640.
        let island = Island()
        island.hasTrack = true
        island.visible = true
        island.expanded = true
        save(SocialCard(player: player, island: island), scale: 1, to: dir.appendingPathComponent("og.png"))

        // DMG oynasi foni (660x400): oddiy va Retina uchun, render-assets.sh bitta .tiff qiladi.
        save(DMGBackground(), scale: 1, to: dir.appendingPathComponent("dmg-bg.png"))
        save(DMGBackground(), scale: 2, to: dir.appendingPathComponent("dmg-bg@2x.png"))
    }

    /// ImageRenderer tizim elementlarini (tugma, ro'yxat) chiza olmaydi: ular ekranga chiqmaydigan oynada chiziladi.
    @MainActor
    private static func saveNative<V: View>(_ view: V, size: CGSize, to url: URL) {
        _ = NSApplication.shared
        let window = AppWindow.make(width: size.width) {} content: { _ in view }
        window.setContentSize(size)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5)) // ro'yxat qatorlari keyingi aylanishda joylashadi
        guard let content = window.contentView?.superview,
              let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
        content.cacheDisplay(in: content.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        print("Saqlandi: \(url.lastPathComponent)")
    }

    @MainActor
    private static func save<V: View>(_ view: V, scale: CGFloat, to url: URL) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        guard let cg = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
            print("Chizib bo'lmadi: \(url.lastPathComponent)")
            return
        }
        try? png.write(to: url)
        print("Saqlandi: \(url.lastPathComponent)")
    }
}

/// Havola ulashilganda chiqadigan rasm: chapda nom va qisqa tavsif, o'ngda ochiq island.
struct SocialCard: View {
    let player: Player
    let island: Island

    var body: some View {
        HStack(spacing: 40) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 18) {
                    AppIconView().frame(width: 1024, height: 1024).scaleEffect(96 / 1024).frame(width: 96, height: 96)
                    Text("NowBar").font(.system(size: 64, weight: .bold)).foregroundStyle(.white)
                }
                Text("Mac uchun Dynamic Island")
                    .font(.system(size: 40, weight: .semibold)).foregroundStyle(.white)
                Text("Hozir qo'yilgan musiqa notch atrofida.\nSpotify, Yandex Music, YouTube va boshqalar.")
                    .font(.system(size: 24)).foregroundStyle(.white.opacity(0.65)).lineSpacing(6)
                Text("Tekin · ochiq kod · nowbar.renth.uz")
                    .font(.system(size: 22, weight: .medium)).foregroundStyle(Player.green)
                    .padding(.top, 8)
            }
            .fixedSize()
            DemoStage(player: player, island: island, animated: false)
                .frame(width: Island.expandedWidth + 80, height: island.expandedSize.height + 70)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .scaleEffect(1.05)
        }
        .frame(width: 1280, height: 640)
        .background(LinearGradient(colors: [Color(red: 0.12, green: 0.1, blue: 0.2), Color(red: 0.03, green: 0.03, blue: 0.06)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}

/// DMG ochilganda ko'rinadigan oyna foni. Belgilar release.sh dagi dmgbuild sozlamasi bo'yicha
/// (180, 200) va (480, 200) nuqtalarda turadi; strelka ularning orasida.
/// Fon och rangda: Finder belgi nomlarini qora yozadi, qorong'i fonda ular o'qilmaydi.
struct DMGBackground: View {
    private let ink = Color(red: 0.16, green: 0.13, blue: 0.24)
    private let warm = [Color(red: 0.98, green: 0.36, blue: 0.45), Color(red: 1.0, green: 0.74, blue: 0.42)]

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.98, green: 0.97, blue: 1.0), Color(red: 0.92, green: 0.9, blue: 0.97)],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [warm[0].opacity(0.12), .clear], center: UnitPoint(x: 0.5, y: 0.5),
                           startRadius: 0, endRadius: 300)

            VStack(spacing: 4) {
                Text("NowBar'ni o'rnatish").font(.system(size: 20, weight: .bold)).foregroundStyle(ink)
                Text("Mac uchun Dynamic Island").font(.system(size: 12.5)).foregroundStyle(ink.opacity(0.5))
            }
            .position(x: 330, y: 58)

            // Strelka: chap belgidan o'ng belgiga, yengil yoy.
            Path { p in
                p.move(to: CGPoint(x: 265, y: 206))
                p.addQuadCurve(to: CGPoint(x: 392, y: 206), control: CGPoint(x: 330, y: 178))
            }
            .stroke(LinearGradient(colors: warm, startPoint: .leading, endPoint: .trailing),
                    style: StrokeStyle(lineWidth: 3.5, lineCap: .round, dash: [2, 9]))
            Path { p in
                p.move(to: CGPoint(x: 380, y: 194))
                p.addLine(to: CGPoint(x: 394, y: 207))
                p.addLine(to: CGPoint(x: 378, y: 216))
            }
            .stroke(warm[1], style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))

            VStack(spacing: 5) {
                Text("NowBar belgisini Applications papkasiga sudrang")
                    .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(ink.opacity(0.8))
                Text("Drag NowBar to Applications · Перетащите NowBar в Applications")
                    .font(.system(size: 11)).foregroundStyle(ink.opacity(0.45))
            }
            .position(x: 330, y: 330)
        }
        .frame(width: 660, height: 400)
    }
}

/// Ilova ikonkasi: qorong'i squircle ichida island (muqova + ekvalayzer). 1024x1024, Apple'ning 824px grid'i bilan.
struct AppIconView: View {
    private let warm = [Color(red: 0.98, green: 0.36, blue: 0.45), Color(red: 1.0, green: 0.74, blue: 0.42)]

    var body: some View {
        let squircle = RoundedRectangle(cornerRadius: 185, style: .continuous)
        ZStack {
            squircle.fill(LinearGradient(colors: [Color(red: 0.17, green: 0.15, blue: 0.24),
                                                  Color(red: 0.05, green: 0.05, blue: 0.08)],
                                         startPoint: .top, endPoint: .bottom))
            RadialGradient(colors: [warm[0].opacity(0.45), .clear], center: .center, startRadius: 0, endRadius: 400)
                .clipShape(squircle)
            squircle.strokeBorder(.white.opacity(0.08), lineWidth: 3)

            Capsule()
                .fill(.black)
                .frame(width: 620, height: 220)
                .overlay {
                    HStack {
                        RoundedRectangle(cornerRadius: 36, style: .continuous)
                            .fill(LinearGradient(colors: warm, startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 136, height: 136)
                        Spacer()
                        HStack(spacing: 20) {
                            ForEach(Array([0.5, 1.0, 0.38, 0.78].enumerated()), id: \.offset) { _, level in
                                Capsule()
                                    .fill(LinearGradient(colors: [warm[1], warm[0]], startPoint: .top, endPoint: .bottom))
                                    .frame(width: 28, height: 136 * level)
                            }
                        }
                    }
                    .padding(.horizontal, 44)
                }
                .shadow(color: .black.opacity(0.55), radius: 30, y: 18)
        }
        .frame(width: 824, height: 824)
        .frame(width: 1024, height: 1024)
    }
}
