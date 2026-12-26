import SwiftUI

extension Island.Page {
    var symbol: String {
        switch self {
        case .home: return "house.fill"
        case .player: return "music.note"
        case .module(let id): return Modules.shared[id]?.symbol ?? ""
        case .settings: return "gearshape.fill"
        case .more: return "ellipsis"
        case .notice: return ""
        }
    }

    var title: String {
        switch self {
        case .home: return L.home
        case .player: return L.music
        case .module(let id): return Modules.shared[id]?.title ?? ""
        case .settings: return L.settings
        case .more: return L.more
        case .notice: return ""
        }
    }
}

extension Modules {
    /// Musiqa sahifasining tartibdagi nomi: u modul emas, lekin joyini almashtirsa bo'ladi.
    static let player = "player"
    private static let orderKey = "pageOrder"

    /// Saqlangan tartib. Yangi modul oxiriga emas, o'zining odatiy joyiga tushadi: ro'yxatdagi oldingi qo'shnisidan keyin.
    static func order(_ all: [String], saved: [String]) -> [String] {
        var result = saved.filter(all.contains)
        for (index, id) in all.enumerated() where !result.contains(id) {
            let previous = index > 0 ? result.firstIndex(of: all[index - 1]) : nil
            result.insert(id, at: previous.map { $0 + 1 } ?? 0)
        }
        return result
    }

    /// Ko'rinadigan qatorlarning yangi tartibi. Ko'rinmaydiganlari (bu Mac'da ishlamaydigan modul) joyida qoladi.
    static func reorder(_ all: [String], visible: [String]) -> [String] {
        var next = visible.makeIterator()
        return all.map { visible.contains($0) ? next.next() ?? $0 : $0 }
    }

    var pageOrder: [String] {
        get {
            Self.order([Self.player] + all.map(\.id), saved: UserDefaults.standard.stringArray(forKey: Self.orderKey) ?? [])
        }
        set {
            objectWillChange.send()
            UserDefaults.standard.set(newValue, forKey: Self.orderKey)
        }
    }

    /// Bosh sahifa va sozlamalar orasidagi sahifalar.
    var orderedPages: [Island.Page] {
        let on = Set(pages.map(\.id))
        return pageOrder.compactMap { $0 == Self.player ? .player : on.contains($0) ? .module($0) : nil }
    }
}

extension Island {
    /// Notch yonidagi belgilar. Hammasi sig'masa, boshidagilari, "Yana" va sozlamalar qoladi: joylari doim bir xil,
    /// surilib yurmaydi. "Yana" qolganlarini island ichida ochadi (menyu emas: kursor island'dan chiqib, u yopilib qolardi).
    static func strip(_ pages: [Page], notch: CGFloat) -> (left: [Page], right: [Page], cell: CGFloat) {
        // Belgi chetdagi matn bilan bir chiziqda turadi, shuning uchun katakning bo'sh cheti pad ichiga chiqadi.
        let side = (expandedWidth - notch) / 2 - pad - stripIcon / 2
        let perSide = max(Int((side / stripMinCell + 0.5).rounded(.down)), 2)
        let fits = pages.count <= 2 * perSide
        let shown = fits ? pages : Array(pages.prefix(2 * perSide - 2)) + [.more, .settings]
        let half = (shown.count + 1) / 2
        return (Array(shown.prefix(half)), Array(shown.dropFirst(half)), min(stripCell, side / (CGFloat(half) - 0.5)))
    }
    static let stripIcon: CGFloat = 12
    private static let stripCell: CGFloat = 26
    /// Bundan tor katakni bosish noqulay.
    private static let stripMinCell: CGFloat = 22

    var stripPages: (left: [Page], right: [Page], cell: CGFloat) { Self.strip(pages, notch: notch.width) }

    /// "Yana" sahifasidan surish: oldinga - birinchi sig'magan sahifa, orqaga - oxirgi ko'rinib turgani.
    func moreIndex(_ step: Int) -> Int {
        let visible = stripPages.left.count + stripPages.right.count - 2
        return step > 0 ? visible - 1 : visible
    }
}

/// Ochiq island'da notch'ning ikki yonidagi sahifa belgilari. Notch balandligida turadi: island balandlashmaydi.
struct PageStrip: View {
    @ObservedObject var island: Island
    var accent: Color
    @ObservedObject private var language = Language.shared
    private static let floatingCell: CGFloat = 34

    var body: some View {
        // Kattalashtirilgan ekranda notch kengroq: belgilar siqiladi, lekin uning ostiga kirib ketmaydi.
        let strip = island.stripPages
        // Notch'siz kartada o'rta bo'sh emas: belgilar bitta qator bo'lib markazda turadi.
        let count = CGFloat(strip.left.count + strip.right.count)
        let cell = island.floating
            ? min(Self.floatingCell, (Island.expandedWidth - 2 * Island.pad) / count)
            : strip.cell
        HStack(spacing: 0) {
            ForEach(strip.left, id: \.self) { button($0, cell) }
            if !island.floating { Spacer(minLength: 0) }
            ForEach(strip.right, id: \.self) { button($0, cell) }
        }
        // Belgilar chetdagi matn va tugmalar bilan bir chiziqda tursin.
        .padding(.horizontal, Island.pad - (cell - Island.stripIcon) / 2)
        .frame(width: Island.expandedWidth, height: island.notch.height)
    }

    private func button(_ page: Island.Page, _ cell: CGFloat) -> some View {
        Button { island.page = page } label: {
            Image(systemName: page.symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(isSelected(page) ? accent : .white.opacity(0.4))
                .frame(width: cell, height: island.notch.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help(page.title)
        .accessibilityLabel(page.title)
        .animation(.easeOut(duration: 0.2), value: island.page)
    }

    /// Ochiq sahifaning o'z belgisi sig'magan bo'lsa, "Yana" belgilanadi.
    private func isSelected(_ page: Island.Page) -> Bool {
        if page == island.page { return true }
        let strip = island.stripPages
        return page == .more && island.pages.contains(island.page) && !(strip.left + strip.right).contains(island.page)
    }
}

/// Hamma sahifalar nomi bilan. Balandligi Island.moreBody formulasiga 1:1 mos.
struct MorePage: View {
    @ObservedObject var island: Island
    @ObservedObject private var language = Language.shared

    var body: some View {
        let pages = island.pages
        VStack(spacing: Island.moreGap) {
            Color.clear.frame(height: island.notch.height + Island.topGap - Island.moreGap)
            ForEach(Array(stride(from: 0, to: pages.count, by: Island.moreColumns)), id: \.self) { start in
                HStack(spacing: Island.moreGap) {
                    ForEach(0..<Island.moreColumns, id: \.self) { column in
                        if pages.indices.contains(start + column) { tile(pages[start + column]) } else { Color.clear }
                    }
                }
                .frame(height: Island.moreTile)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Island.pad)
        .frame(width: island.expandedSize.width, height: island.expandedSize.height)
    }

    private func tile(_ page: Island.Page) -> some View {
        Button { island.page = page } label: {
            VStack(spacing: 4) {
                Image(systemName: page.symbol).font(.system(size: 14, weight: .semibold)).frame(height: 17)
                Text(page.title).font(.system(size: 10, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: Island.coverRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

/// Bosh sahifa: vaqt, salomlashish, sana, batareya va hozir faol bo'lgan hamma narsa. Qator bosilsa o'z sahifasi ochiladi.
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
            if let glance = island.glance {
                gap
                row(.module(glance.module.id)) { glance.view } text: { EmptyView() } trailing: { EmptyView() }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Island.pad)
        .frame(width: island.expandedSize.width, height: island.expandedSize.height)
    }

    private var gap: some View { Color.clear.frame(height: Island.homeGap) }

    private var clock: some View {
        TimelineView(.everyMinute) { ctx in
            HStack(spacing: 12) {
                Text(ctx.date, format: .dateTime.hour().minute())
                    .font(.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L.greeting(ctx.date)).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    Text(L.day(ctx.date)).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.55))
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
