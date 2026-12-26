import AppKit
import ServiceManagement
import SwiftUI

/// Birinchi ishga tushishda (va menyudagi "Qo'llanma"dan) ochiladigan xush kelibsiz oynasi.
final class WelcomeController {
    static let shownKey = "welcomeShown"
    private var window: NSWindow?

    static var wasShown: Bool { UserDefaults.standard.bool(forKey: shownKey) }

    func show() {
        if window == nil {
            window = AppWindow.make(width: WelcomeView.width) { [weak self] in self?.window?.close() } content: { close in
                WelcomeView(onDone: close)
            }
        }
        UserDefaults.standard.set(true, forKey: Self.shownKey)
        if let window { AppWindow.present(window) }
    }
}

struct WelcomeView: View {
    var onDone: () -> Void
    /// Ochiq namunaviy island soyasi bilan sig'adi.
    static let width = Island.expandedWidth + 60

    @StateObject private var player = Player()
    @StateObject private var island = Island(modules: Modules([]))
    @ObservedObject private var language = Language.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(spacing: 0) {
            DemoStage(player: player, island: island)
                .frame(height: 200) // ochiq island (32 + 128) va soyasi sig'adi

            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L.welcomeTitle)
                        .font(.system(size: 24, weight: .bold))
                    Text(L.welcomeText)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 16) {
                    step("music.note", L.stepPlay,
                         L.stepPlayText)
                    step("cursorarrow.motionlines", L.stepHover,
                         L.stepHoverText)
                    step("gearshape", L.stepSettings,
                         L.stepSettingsText)
                }

                Divider().opacity(0.5)

                Toggle(L.launchAtLogin, isOn: $launchAtLogin)
                    .toggleStyle(.switch)
                    .onChange(of: launchAtLogin) { _, on in
                        try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                    }

                Button(action: onDone) {
                    Text(L.start)
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                }
                .buttonStyle(.borderedProminent)
                .tint(player.accent.opacity(0.9))
                .foregroundStyle(.black)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            }
            .padding(28)
        }
        .frame(width: Self.width)
        .ignoresSafeArea() // demo sahna sarlavha ostigacha: oyna tugmalari soxta menu bar ustida turadi
        .onAppear {
            player.showDemo()
            island.hasTrack = true
            island.visible = true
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
