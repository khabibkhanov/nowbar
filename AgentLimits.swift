import SwiftUI

/// Obuna limitining bitta oynasi (5 soatlik, haftalik ...). Faqat asbobning o'zi aytgan son: taxmin qilinmaydi.
struct AgentLimit: Codable, Equatable {
    let minutes: Int
    /// Ishlatilgani, 0...100.
    var used: Double
    let resets: Date
    var updated: Date
}

/// AI asboblarning limitlari. Tokenlar o'qilmaydi va tarmoqqa chiqilmaydi: Claude Code ularni status line buyrug'iga beradi,
/// Codex o'z seans fayliga yozadi. Gemini CLI, OpenCode va Cursor hook'larida limit yo'q.
final class AgentLimits: ObservableObject {
    static let warning: Double = 90
    private static let key = "agents.limits"

    /// Kalit - asbob id'si, oynalar qisqasidan uzuniga.
    @Published private(set) var all: [String: [AgentLimit]] = [:]
    var post: (Notice) -> Void = { _ in }

    private let codexFolder: URL
    private let defaults: UserDefaults
    private let queue = DispatchQueue(label: "nowbar.agents.limits", qos: .utility)
    private var expiry: Timer?
    private var readsCodex = false

    init(home: URL, defaults: UserDefaults = .standard) {
        codexFolder = home.appendingPathComponent(".codex/sessions")
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key), let saved = try? JSONDecoder().decode([String: [AgentLimit]].self, from: data) {
            all = saved
        }
        prune()
    }

    // MARK: Manbalar

    /// Claude Code status line'ga beradigan JSON. Limit faqat obunada va birinchi javobdan keyin bo'ladi.
    func takeClaude(_ body: [String: Any], now: Date = Date()) {
        guard let limits = body["rate_limits"] as? [String: Any] else { return }
        store([("five_hour", 5 * 60), ("seven_day", 7 * 24 * 60)].compactMap { name, minutes in
            Self.limit(limits[name], used: "used_percentage", minutes: minutes, updated: now)
        }, of: .claude, now: now)
    }

    /// Codex limitni javobdan keyin yozadi: hodisadan biroz keyin o'qiymiz, ketma-ket hodisalar bitta o'qishga yig'iladi.
    func readCodex(after delay: TimeInterval = 1.5) {
        guard !readsCodex else { return }
        readsCodex = true
        queue.asyncAfter(deadline: .now() + delay) { [weak self, codexFolder] in
            let found = Self.codexLimits(in: codexFolder)
            DispatchQueue.main.async {
                self?.readsCodex = false
                self?.store(found, of: .codex)
            }
        }
    }

    /// Oxirgi yozilgan seans fayllarining faqat dumi o'qiladi, suhbat matni saqlanmaydi.
    static func codexLimits(in folder: URL) -> [AgentLimit] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        let files = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys))?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "jsonl" }
            .map { ($0, (try? $0.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
        for (file, _) in files.prefix(3) {
            guard let handle = try? FileHandle(forReadingFrom: file) else { continue }
            defer { try? handle.close() }
            let size = (try? handle.seekToEnd()) ?? 0
            try? handle.seek(toOffset: size > 512 * 1024 ? size - 512 * 1024 : 0)
            guard let tail = try? handle.readToEnd() else { continue }
            for line in tail.split(separator: 10).reversed() where line.range(of: Data(#""rate_limits""#.utf8)) != nil {
                let found = codexLimits(line: Data(line))
                if !found.isEmpty { return found }
            }
        }
        return []
    }

    private static let isoDate: ISO8601DateFormatter = {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format
    }()

    private static func codexLimits(line: Data) -> [AgentLimit] {
        guard let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let payload = root["payload"] as? [String: Any], payload["type"] as? String == "token_count",
              let limits = payload["rate_limits"] as? [String: Any],
              // Ayrim modellarning alohida limiti ham shu yerga yoziladi: umumiysi "codex".
              (limits["limit_id"] as? String ?? "codex") == "codex",
              let written = (root["timestamp"] as? String).flatMap(isoDate.date)
        else { return [] }
        return ["primary", "secondary"].compactMap { name in
            let minutes = ((limits[name] as? [String: Any])?["window_minutes"] as? NSNumber)?.intValue ?? 0
            return limit(limits[name], used: "used_percent", minutes: minutes, updated: written)
        }
    }

    private static func limit(_ value: Any?, used: String, minutes: Int, updated: Date) -> AgentLimit? {
        guard let window = value as? [String: Any], minutes > 0, let percent = (window[used] as? NSNumber)?.doubleValue,
              let resets = (window["resets_at"] as? NSNumber)?.doubleValue, percent.isFinite else { return nil }
        return AgentLimit(minutes: minutes, used: min(max(percent, 0), 100), resets: Date(timeIntervalSince1970: resets), updated: updated)
    }

    // MARK: Saqlash

    private func store(_ found: [AgentLimit], of tool: AgentTool, now: Date = Date()) {
        var list = all[tool.id] ?? []
        for limit in found where limit.resets > now {
            let old = list.first { $0.minutes == limit.minutes }
            // Bir oyna ichida foiz kamaymaydi: kami eski ma'lumotli boshqa seansdan kelgan.
            let isSame = old.map { abs($0.resets.timeIntervalSince(limit.resets)) < 60 } ?? false
            if let old, isSame, old.used > limit.used || old.updated > limit.updated { continue }
            list.removeAll { $0.minutes == limit.minutes }
            list.append(limit)
            if limit.used >= Self.warning, !isSame || (old?.used ?? 0) < Self.warning {
                post(Notice(symbol: "gauge.with.dots.needle.100percent", tint: AgentWing.alert,
                            title: L.agentLimitNear(tool.name, limit.used),
                            text: L.agentLimitWindow(limit.minutes) + " · " + L.agentLimitResets(limit.resets, now: now)))
            }
        }
        list.sort { $0.minutes < $1.minutes }
        if list != all[tool.id] ?? [] { all[tool.id] = list }
        prune(now: now)
    }

    /// Muddati o'tgan son yolg'on bo'lib qolmasin: oyna yangilangan zahoti olib tashlanadi.
    private func prune(now: Date = Date()) {
        let fresh = all.mapValues { $0.filter { $0.resets > now } }.filter { !$0.value.isEmpty }
        if fresh != all { all = fresh }
        defaults.set(try? JSONEncoder().encode(all), forKey: Self.key)
        expiry?.invalidate()
        expiry = all.values.joined().map(\.resets).min().map { date in
            let timer = Timer(fire: date.addingTimeInterval(1), interval: 0, repeats: false) { [weak self] _ in self?.prune() }
            RunLoop.main.add(timer, forMode: .common)
            return timer
        }
    }

    func showDemo() {
        let now = Date()
        all = ["claude": [AgentLimit(minutes: 300, used: 42, resets: now + 2 * 3600, updated: now),
                          AgentLimit(minutes: 10080, used: 91, resets: now + 3 * 86400, updated: now)],
               "codex": [AgentLimit(minutes: 43200, used: 18, resets: now + 12 * 86400, updated: now - 3 * 3600)]]
    }
}

/// Bitta asbobning limitlari: har bir oynaga ingichka chiziq, foiz va yangilanish vaqti.
struct AgentLimitCard: View {
    static let height: CGFloat = 56
    let tool: AgentTool
    let limits: [AgentLimit]
    var accent: Color

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                AgentIcon(tool: tool, side: 14)
                Text(L.agentLimitTitle(tool.name)).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white)
                Spacer(minLength: 0)
                // Son asbob oxirgi marta ishlagan paytdagi holat.
                Text(L.agentLimitUpdated(limits.map(\.updated).max() ?? Date()))
                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
            }
            HStack(spacing: 16) { ForEach(limits, id: \.minutes) { window($0) } }
        }
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(height: Self.height)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: Island.coverRadius, style: .continuous))
    }

    private func window(_ limit: AgentLimit) -> some View {
        let tint = limit.used >= AgentLimits.warning ? AgentWing.alert : accent
        return VStack(spacing: 4) {
            HStack(spacing: 4) {
                Text(L.agentLimitWindow(limit.minutes)).foregroundStyle(.white.opacity(0.55))
                Text("\(Int(limit.used))%").fontWeight(.semibold).monospacedDigit()
                    .foregroundStyle(limit.used >= AgentLimits.warning ? AgentWing.alert : .white.opacity(0.85))
                Spacer(minLength: 0)
                Text(L.agentLimitResets(limit.resets)).foregroundStyle(.white.opacity(0.55)).minimumScaleFactor(0.8)
            }
            .font(.system(size: 10.5))
            Capsule().fill(.white.opacity(0.14)).frame(height: 3)
                .overlay(alignment: .leading) {
                    GeometryReader { Capsule().fill(tint).frame(width: $0.size.width * limit.used / 100) }
                }
        }
        .accessibilityElement(children: .combine)
    }
}

extension L {
    static func agentLimitTitle(_ name: String) -> String {
        t("\(name) · ishlatilgan limit", "\(name) · израсходовано", "\(name) · limit used")
    }
    static func agentLimitWindow(_ minutes: Int) -> String {
        if minutes < 24 * 60 {
            let hours = max(minutes / 60, 1)
            return t("\(hours) soatlik", "\(hours) ч", "\(hours) h")
        }
        let days = minutes / (24 * 60)
        return t("\(days) kunlik", "\(days) дн.", "\(days) days")
    }
    static func agentLimitResets(_ date: Date, now: Date = Date()) -> String {
        let when = agentMoment(date, now: now)
        return t("\(when) yangilanadi", "сброс \(when)", "resets \(when)")
    }
    static func agentLimitUpdated(_ date: Date) -> String {
        let when = agentMoment(date)
        return t("holat: \(when)", "данные: \(when)", "as of \(when)")
    }
    static func agentLimitNear(_ name: String, _ used: Double) -> String {
        t("\(name): limitning \(Int(used))% i ketdi", "\(name): израсходовано \(Int(used))% лимита", "\(name): \(Int(used))% of the limit used")
    }
    /// Bugun bo'lsa soat, aks holda sana va soat.
    private static func agentMoment(_ date: Date, now: Date = Date()) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: Language.shared.current.rawValue)
        format.setLocalizedDateFormatFromTemplate(Calendar.current.isDate(date, inSameDayAs: now) ? "Hmm" : "dMMMHmm")
        return format.string(from: date)
    }
}
