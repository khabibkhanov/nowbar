import AppKit
import ServiceManagement
import SwiftUI

/// Island ichidagi sozlamalar sahifasi (⚙ tugmasi). Menu bar belgisi o'rnini bosadi.
/// Balandliklar Island.settingsBody formulasiga 1:1 mos.
struct IslandSettings: View {
    @ObservedObject var player: Player
    @ObservedObject var island: Island
    @ObservedObject private var language = Language.shared
    @ObservedObject private var lyrics = Lyrics.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    private let hasBattery = Battery.read() != nil

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: island.notch.height + Island.topGap)

            HStack(spacing: 8) {
                IslandIconButton(symbol: "chevron.left", help: L.back) { island.page = .player }
                Text(L.settings)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                Text("NowBar \(version)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.35))
            }
            .frame(height: Island.control)

            Color.clear.frame(height: 10)

            row(L.color) {
                Segmented(options: [L.albumColor, L.appColor], selected: player.useAlbumColor ? 0 : 1,
                          accent: player.accent) { player.useAlbumColor = $0 == 0 }
            }

            Color.clear.frame(height: 6)

            row(L.lyrics) {
                Segmented(options: [L.lyricsOff, L.lyricsOpen, L.lyricsAlways], selected: lyrics.mode.rawValue,
                          accent: player.accent) { lyrics.setMode(Lyrics.Mode.allCases[$0]) }
            }
            // Yoqishdan oldin ham ko'rinadi: nima yuborilishi yashirin qolmasin.
            Text(lyrics.mode == .always ? L.lyricsAlwaysNote : L.lyricsNote)
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.45))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Island.settingsNote)

            Color.clear.frame(height: 6)

            row(L.extras) {
                HStack(spacing: 6) {
                    chip(L.timer, "timer", on: $island.timerEnabled)
                    if hasBattery { chip(L.battery, "bolt.fill", on: $island.batteryNotices) }
                }
            }

            Color.clear.frame(height: 6)

            row(L.launchAtLogin) {
                Toggle("", isOn: $launchAtLogin)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(player.accent)
                    .onChange(of: launchAtLogin) { _, on in
                        try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                    }
            }

            Color.clear.frame(height: 6)

            row(L.hideInFullScreen) {
                Toggle("", isOn: $island.hideInFullScreen)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(player.accent)
            }

            Color.clear.frame(height: 6)

            row(L.autoUpdate) {
                Toggle("", isOn: $island.autoUpdate)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(player.accent)
            }

            Color.clear.frame(height: 6)

            row(L.language) {
                let choices = Language.Choice.allCases
                Segmented(options: choices.map { $0 == .auto ? L.automatic : $0.rawValue.uppercased() },
                          selected: choices.firstIndex(of: language.choice) ?? 0,
                          accent: player.accent) { language.choice = choices[$0] }
            }

            Color.clear.frame(height: 10)

            HStack(spacing: 6) {
                IslandPill(title: L.feedback, symbol: "bubble.left.fill") { island.showFeedback() }
                IslandPill(title: L.update, symbol: "arrow.triangle.2.circlepath") { island.checkForUpdates() }
                Spacer()
                IslandIconButton(symbol: "questionmark", help: L.guide) { island.showGuide() }
                IslandIconButton(symbol: "power", help: L.quit) { NSApp.terminate(nil) }
            }
            .frame(height: Island.control)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, Island.pad)
        .frame(width: island.expandedSize.width, height: island.expandedSize.height)
    }

    /// Qo'shimcha funksiya tugmasi: har biriga alohida qator ochilmaydi, sozlamalar ixcham qoladi.
    private func chip(_ title: String, _ symbol: String, on: Binding<Bool>) -> some View {
        IslandPill(title: title, symbol: symbol, highlight: on.wrappedValue ? player.accent : nil) { on.wrappedValue.toggle() }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.85))
            Spacer()
            content()
        }
        .frame(height: Island.control)
    }
}

// MARK: - Island boshqaruv elementlari (hammasi Island.control = 28pt balandlikda)

/// Dumaloq ikonka tugmasi: ⚙, orqaga.
struct IslandIconButton: View {
    let symbol: String
    let help: String
    /// Yoqilgan holat (aralash, takrorlash): belgi shu rangda.
    var highlight: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(highlight ?? .white.opacity(0.7))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: Island.control, height: Island.control)
                .background(.white.opacity(0.1), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .help(help)
    }
}

/// Matnli amal tugmasi (kapsula).
struct IslandPill: View {
    let title: String
    let symbol: String
    /// Yoqilgan holat: fon shu rangda, matn qora (Segmented'dagi tanlov kabi).
    var highlight: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                Text(title).font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(highlight == nil ? .white.opacity(0.85) : .black)
            .padding(.horizontal, 10)
            .frame(height: Island.control)
            .background(highlight ?? .white.opacity(0.1), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
    }
}

/// Segmentli tanlov: bitta yo'lak ichida tanlangan bo'lak aksent rangda.
struct Segmented: View {
    let options: [String]
    let selected: Int
    let accent: Color
    let onSelect: (Int) -> Void
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { index, title in
                Button { onSelect(index) } label: {
                    Text(title)
                        .font(.system(size: 11.5, weight: index == selected ? .semibold : .medium))
                        .foregroundStyle(index == selected ? .black : .white.opacity(0.7))
                        .padding(.horizontal, 10)
                        .frame(height: Island.control - 4)
                        .background {
                            if index == selected {
                                Capsule().fill(accent).matchedGeometryEffect(id: "selection", in: ns)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(.white.opacity(0.1), in: Capsule())
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: selected)
    }
}
