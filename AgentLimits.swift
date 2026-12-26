import SwiftUI

/// Obuna limitining bitta oynasi (5 soatlik, haftalik ...). Faqat asbobning o'zi aytgan son: taxmin qilinmaydi.
struct AgentLimit: Codable, Equatable {
    let minutes: Int
    /// Ishlatilgani, 0...100.
    var used: Double
    let resets: Date
    var updated: Date
}

/// AI asboblarning limitlari. NowBar tokenlarni o'qimaydi: Claude Code'dan uning o'z `/usage` buyrug'i so'raladi (model
/// ishlatilmaydi, limit sarflanmaydi), Codex esa o'z seans fayliga yozadi. Gemini CLI, OpenCode va Cursor'da bunday yo'l yo'q.
final class AgentLimits: ObservableObject {
    /// Nega son yo'q.
    enum Problem { case reading, notFound, noPlan, failed, unused }

    static let tools = [AgentTool.claude, .codex]
    static let warning: Double = 90
    /// Claude Code'ni har so'rash bir necha soniya ishlaydi: fonda bundan tez-tez so'ralmaydi.
    private static let eventAge: TimeInterval = 5 * 60
    static let pageAge: TimeInterval = 60
    private static let key = "agents.limits"

    /// Kalit - asbob id'si, oynalar qisqasidan uzuniga.
    @Published private(set) var all: [String: [AgentLimit]] = [:]
    @Published private(set) var problems: [String: Problem] = [:]
    var post: (Notice) -> Void = { _ in }

    private let home: URL
    private let codexFolder: URL
    private let defaults: UserDefaults
    private let queue = DispatchQueue(label: "nowbar.agents.limits", qos: .utility)
    private var expiry: Timer?
    private var readsCodex = false
    private var readsClaude = false
    private var askedClaude = Date.distantPast

    init(home: URL, defaults: UserDefaults = .standard) {
        self.home = home
        codexFolder = home.appendingPathComponent(".codex/sessions")
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key), let saved = try? JSONDecoder().decode([String: [AgentLimit]].self, from: data) {
            all = saved
        }
        prune()
    }

    // MARK: Manbalar

    func read(_ tool: AgentTool, maxAge: TimeInterval = eventAge) {
        switch tool.id {
        case AgentTool.claude.id: readClaude(maxAge: maxAge)
        case AgentTool.codex.id: readCodex()
        default: break
        }
    }

    /// Terminal va Claude ilovasidagi ishlatish bitta hisobda: javob ikkalasini ham qamraydi.
    private func readClaude(maxAge: TimeInterval) {
        guard !readsClaude, Date().timeIntervalSince(askedClaude) > maxAge else { return }
        readsClaude = true
        askedClaude = Date()
        if all[AgentTool.claude.id] == nil { problems[AgentTool.claude.id] = .reading }
        queue.async { [weak self, home] in
            let answer = Self.askClaude(home: home)
            DispatchQueue.main.async {
                guard let self else { return }
                self.readsClaude = false
                switch answer {
                case .success(let limits):
                    self.store(limits, of: .claude)
                    self.problems[AgentTool.claude.id] = .unused
                case .failure(let error): self.problems[AgentTool.claude.id] = error.problem
                }
            }
        }
    }

    struct Failure: Error { let problem: Problem }

    /// Foydalanuvchining sozlamalari, hook'lari va MCP serverlari yuklanmaydi, seans tarixga yozilmaydi.
    static func askClaude(home: URL) -> Result<[AgentLimit], Failure> {
        guard let path = AgentTool.path(of: AgentTool.claude.command, home: home) else { return .failure(Failure(problem: .notFound)) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["-p", "/usage", "--output-format", "stream-json", "--verbose", "--setting-sources", "",
                             "--no-session-persistence", "--strict-mcp-config", "--tools", ""]
        process.environment = ["HOME": home.path, "USER": NSUserName(), "TMPDIR": NSTemporaryDirectory(),
                               // npm orqali o'rnatilgani node'ni o'z yonidan topadi.
                               "PATH": (path as NSString).deletingLastPathComponent + ":/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"]
        // Loyiha papkasi emas: Claude Code u yerdagi hech narsani o'qimasin.
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        // Quvur emas, fayl: osilib qolgan bola jarayon quvurni ochiq ushlab, o'qishni cheksiz to'xtatib qo'yardi.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("nowbar-usage-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let output = try? FileHandle(forWritingTo: file) else { return .failure(Failure(problem: .failed)) }
        defer {
            try? output.close()
            try? FileManager.default.removeItem(at: file)
        }
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return .failure(Failure(problem: .failed)) }
        if ended.wait(timeout: .now() + 30) == .timedOut {
            process.terminate()
            if ended.wait(timeout: .now() + 2) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            return .failure(Failure(problem: .failed))
        }
        return claudeLimits((try? Data(contentsOf: file)) ?? Data(), now: Date())
    }

    /// `usage_report` - Agent SDK'da hujjatlashtirilgan, lekin shakli o'zgarishi mumkin: topilmasa son ko'rsatilmaydi.
    static func claudeLimits(_ output: Data, now: Date) -> Result<[AgentLimit], Failure> {
        for line in output.split(separator: 10) {
            guard let message = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let report = message["usage_report"] as? [String: Any] else { continue }
            guard let rows = (report["rate_limits"] as? [String: Any])?["limits"] as? [[String: Any]]
            else { return .failure(Failure(problem: .noPlan)) }
            let windows = [("session", 5 * 60), ("weekly_all", 7 * 24 * 60)]
            let found = windows.compactMap { kind, minutes -> AgentLimit? in
                guard let row = rows.first(where: { $0["kind"] as? String == kind }),
                      let percent = (row["percent"] as? NSNumber)?.doubleValue,
                      // Oyna hali boshlanmagan bo'lsa vaqti yo'q: ko'rsatadigan narsa ham yo'q.
                      let resets = (row["resets_at"] as? String).flatMap(date) else { return nil }
                return AgentLimit(minutes: minutes, used: min(max(percent, 0), 100), resets: resets, updated: now)
            }
            return found.isEmpty ? .failure(Failure(problem: .unused)) : .success(found)
        }
        return .failure(Failure(problem: .failed))
    }

    /// Codex limitni javobdan keyin yozadi: hodisadan biroz keyin o'qiymiz, ketma-ket hodisalar bitta o'qishga yig'iladi.
    private func readCodex() {
        guard !readsCodex else { return }
        readsCodex = true
        queue.asyncAfter(deadline: .now() + 1.5) { [weak self, codexFolder] in
            let found = Self.codexLimits(in: codexFolder)
            DispatchQueue.main.async {
                self?.readsCodex = false
                self?.store(found, of: .codex)
                self?.problems[AgentTool.codex.id] = .unused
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

    private static func date(_ text: String) -> Date? {
        let format = ISO8601DateFormatter()
        if let date = format.date(from: text) { return date }
        format.formatOptions.insert(.withFractionalSeconds)
        return format.date(from: text)
    }

    private static func codexLimits(line: Data) -> [AgentLimit] {
        guard let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let payload = root["payload"] as? [String: Any], payload["type"] as? String == "token_count",
              let limits = payload["rate_limits"] as? [String: Any],
              // Ayrim modellarning alohida limiti ham shu yerga yoziladi: umumiysi "codex".
              (limits["limit_id"] as? String ?? "codex") == "codex",
              let written = (root["timestamp"] as? String).flatMap(date)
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
            let isSame = old.map { abs($0.resets.timeIntervalSince(limit.resets)) < 60 } ?? false
            if let old, old.updated > limit.updated { continue }
            list.removeAll { $0.minutes == limit.minutes }
            list.append(limit)
            if limit.used >= Self.warning, !isSame || (old?.used ?? 0) < Self.warning {
                post(Notice(symbol: "gauge.with.dots.needle.100percent", tint: AgentWing.alert,
                            title: L.agentLimitNear(tool.name, limit.used),
                            text: L.agentLimitWindow(limit.minutes) + " · " + L.agentLimitResets(limit.resets, now: now),
                            waits: true, isCurrent: { Date() < limit.resets }))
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
    var problem: AgentLimits.Problem?
    var needsTrust = false
    var accent: Color

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                AgentIcon(tool: tool, side: 14)
                Text(L.agentLimitTitle(tool.name)).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white)
                Spacer(minLength: 0)
                // Son asbob oxirgi marta ishlagan paytdagi holat.
                if let updated = limits.map(\.updated).max() {
                    Text(L.agentLimitUpdated(updated)).font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
                }
            }
            if limits.isEmpty, needsTrust {
                HStack(spacing: 8) {
                    Text(L.agentTrust).font(.system(size: 11)).foregroundStyle(AgentWing.alert).minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    AgentTrustButton(tool: tool)
                }
            } else if limits.isEmpty {
                Text(L.agentLimitMissing(tool, problem ?? .unused))
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 16) { ForEach(limits, id: \.minutes) { window($0) } }
            }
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
    static func agentLimitMissing(_ tool: AgentTool, _ problem: AgentLimits.Problem) -> String {
        switch problem {
        case .reading: return t("So'ralyapti...", "Запрашиваем...", "Checking...")
        case .notFound: return t("Limit uchun terminaldagi Claude Code kerak, u topilmadi", "Нужен Claude Code для терминала, он не найден",
                                 "Needs Claude Code for the terminal, which wasn't found")
        case .noPlan: return t("Limit faqat Claude obunasida bo'ladi", "Лимиты есть только в подписке Claude", "Limits exist only on a Claude plan")
        case .failed: return t("Claude Code javob bermadi. Terminalda claude'ga kirganingizni tekshiring",
                               "Claude Code не ответил. Проверьте вход в claude в терминале",
                               "Claude Code didn't answer. Check that you're signed in to claude in the terminal")
        case .unused: return t("\(tool.name)'ni ishlatganingizda chiqadi", "Появится, когда вы воспользуетесь \(tool.name)",
                               "Appears once you use \(tool.name)")
        }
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
