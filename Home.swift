import SwiftUI

extension Island.Page {
    var symbol: String {
        switch self {
        case .home: return "house.fill"
        case .player: return "music.note"
        case .module(let id): return Modules.shared[id]?.symbol ?? ""
        case .settings: return "gearshape.fill"
        case .notice: return ""
        }
    }

    var title: String {
        switch self {
        case .home: return L.home
        case .player: return L.music
        case .module(let id): return Modules.shared[id]?.title ?? ""
        case .settings: return L.settings
        case .notice: return ""
        }
    }
}

/// Ochiq island'da notch'ning ikki yonidagi sahifa belgilari. Notch balandligida turadi: island balandlashmaydi.
struct PageStrip: View {
    @ObservedObject var island: Island
    var accent: Color
    @ObservedObject private var language = Language.shared
    private static let cell: CGFloat = 26

    var body: some View {
        let pages = island.pages
        let side = (Island.expandedWidth - island.notch.width) / 2 - Island.pad
        let half = (pages.count + 1) / 2
        // Kattalashtirilgan ekranda notch kengroq: belgilar siqiladi, lekin uning ostiga kirib ketmaydi.
        let cell = min(Self.cell, side / CGFloat(max(half, 1)))
        HStack(spacing: 0) {
            ForEach(pages.prefix(half), id: \.self) { button($0, cell) }
            Spacer(minLength: 0)
            ForEach(pages.dropFirst(half), id: \.self) { button($0, cell) }
        }
        // Belgilar chetdagi matn va tugmalar bilan bir chiziqda tursin.
        .padding(.horizontal, Island.pad - (cell - 12) / 2)
        .frame(width: Island.expandedWidth, height: island.notch.height)
    }

    private func button(_ page: Island.Page, _ cell: CGFloat) -> some View {
        Button { island.page = page } label: {
            Image(systemName: page.symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(page == island.page ? accent : .white.opacity(0.4))
                .frame(width: cell, height: island.notch.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help(page.title)
        .accessibilityLabel(page.title)
        .animation(.easeOut(duration: 0.2), value: island.page)
    }
}

/// Bosh sahifa: vaqt, sana, batareya va hozir faol bo'lgan hamma narsa. Qator bosilsa o'z sahifasi ochiladi.
/// Balandligi Island.homeBody formulasiga 1:1 mos.
struct HomePage: View {
    @ObservedObject var player: Player
    @ObservedObject var island: Island

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: island.notch.height + Island.topGap)
            clock.frame(height: Island.homeClock)
            // Tartibi Island.opening bilan bir xil: avval modullar (muhimligi bo'yicha), keyin musiqa.
            ForEach(island.modules.active.prefix(Island.homeRows - (island.hasTrack ? 1 : 0)), id: \.module.id) { item in
                gap
                row(.module(item.module.id)) { item.activity.icon.frame(width: 28, height: 28) } text: {
                    Text(item.activity.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                    item.activity.text.font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
                } trailing: { item.activity.trailing }
            }
            if island.hasTrack { gap; music }
            if island.activeCount == 0 { gap; nothing }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Island.pad)
        .frame(width: island.expandedSize.width, height: island.expandedSize.height)
    }

    private var gap: some View { Color.clear.frame(height: Island.homeGap) }

    private var clock: some View {
        TimelineView(.everyMinute) { ctx in
            HStack(spacing: 10) {
                Text(ctx.date, format: .dateTime.hour().minute())
                    .font(.system(size: 28, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L.day(ctx.date))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                    if let glance = island.modules.glance {
                        glance.view
                            .contentShape(Rectangle())
                            .onTapGesture { island.page = .module(glance.module.id) }
                    }
                }
                Spacer()
                if let battery = Battery.read() {
                    HStack(spacing: 4) {
                        Text("\(battery.percent)%").monospacedDigit()
                        Image(systemName: battery.symbol)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(battery.pluggedIn ? .green : battery.percent <= 20 ? .red : .white.opacity(0.6))
                }
            }
            .lineLimit(1)
        }
    }

    private var music: some View {
        let t = player.display
        return row(.player) {
            Cover(image: player.artwork, radius: 6).frame(width: 28, height: 28)
        } text: {
            Text(t.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
            Text(t.artist).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
        } trailing: {
            IslandControl(symbol: t.isPlaying ? "pause.fill" : "play.fill", size: 14) { player.togglePlay() }
            IslandControl(symbol: "forward.fill", size: 12) { player.next() }
        }
    }

    private var nothing: some View {
        row(.player) {
            Image(systemName: "music.note").font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6)).frame(width: 28, height: 28)
        } text: {
            Text(L.nothingPlaying).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
            Text(L.playSomething).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
        } trailing: { EmptyView() }
    }

    private func row<Icon: View, Label: View, Trailing: View>(
        _ page: Island.Page, @ViewBuilder icon: () -> Icon, @ViewBuilder text: () -> Label,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 10) {
                icon()
                VStack(alignment: .leading, spacing: 1) { text() }
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { if island.pages.contains(page) { island.page = page } }
            trailing()
        }
        .padding(.leading, 7)
        .padding(.trailing, 4)
        .frame(height: Island.homeRow)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: Island.coverRadius, style: .continuous))
    }
}
