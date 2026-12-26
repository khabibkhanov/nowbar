import AppKit
import Combine
import Darwin
import SwiftUI

// MARK: - Umumiy model

/// Asbobdan kelgan hodisa, umumiy tilda. Asboblarning o'z formatini faqat `AgentTool` adapterlari biladi.
struct AgentEvent {
    enum Kind {
        case working
        /// Ruxsat so'rovi, island'dan javob berish mumkin.
        case ask(tool: String, input: Any)
        /// Terminalda javob kutilyapti: island faqat xabar beradi.
        case waiting
        /// Asbob (tool) ishlab bo'ldi: demak uning so'roviga javob berilgan.
        case used(tool: String, input: Any)
        case finished
        case failed(String)
        /// Navbat xabarsiz tugagan.
        case idle
        /// Foydalanuvchi to'xtatdi: yordamchi agentlar ham to'xtaydi.
        case interrupted
        case ended
    }

    var session: String
    /// Yordamchi agent (subagent) hodisasi bo'lsa uning belgisi.
    var agent = ""
    var folder: String
    var kind: Kind
}

/// Bitta CLI. Yangi asbob qo'shish: shu yerda yana bitta `static let` va uni `all` ro'yxatiga yozish.
struct AgentTool: Identifiable {
    enum Ability { case answers, status, finish }

    struct Hook {
        let event: String
        var asks = false
        var matcher: String?
        /// Soniyada.
        var timeout = 5
        /// Asbobning shu versiyasidan boshlab bor: eskisi notanish hodisa uchun har ochilganda ogohlantirish chiqaradi.
        var since: String?
    }

    enum Config {
        /// {"hooks": {"Stop": [{"matcher", "hooks": [{"type", "command", "timeout"}]}]}}
        case nested(path: String, unitsPerSecond: Int, hooks: [Hook])
        /// {"version": 1, "hooks": {"stop": [{"command", "timeout"}]}}
        case flat(path: String, hooks: [Hook])
        /// {"nowbar": {"Stop": [{"type", "command", "timeout"}]}}, asbob (tool) hodisalari esa matcher va "hooks" ichida.
        case named(path: String, hooks: [Hook])
        /// Butunlay o'zimizniki bo'lgan plagin fayli.
        case plugin(path: String, text: (_ socket: String) -> String)
    }

    let id: String
    let name: String
    let symbol: String
    let ability: Ability
    /// Asbobning Mac ilovasi. O'rnatilgan bo'lsa uning haqiqiy belgisi ko'rinadi (belgilar NowBar ichida tarqatilmaydi).
    var apps: [String] = []
    /// Terminal buyrug'ining nomi.
    let command: String
    let config: Config
    /// So'rov island'da shuncha turadi (soniya), keyin asbobning o'z so'roviga qaytadi.
    var hold: TimeInterval = 0
    let parse: ([String: Any]) -> AgentEvent?
    var answer: (Bool) -> [String: Any] = { _ in [:] }

    static let all = [claude, codex, antigravity, gemini, opencode, cursor, copilot, qwen, devin, amp]

    static let claude = AgentTool(
        id: "claude", name: "Claude Code", symbol: "asterisk", ability: .answers, apps: ["com.anthropic.claudefordesktop"], command: "claude",
        config: .nested(path: ".claude/settings.json", unitsPerSecond: 1, hooks: [
            Hook(event: "UserPromptSubmit"),
            Hook(event: "PermissionRequest", asks: true),
            Hook(event: "PostToolUse"),
            Hook(event: "PostToolUseFailure"),
            Hook(event: "Notification", matcher: "permission_prompt|idle_prompt"),
            Hook(event: "Stop"),
            Hook(event: "StopFailure", since: "2.1.78"),
            Hook(event: "Interrupt", since: "2.1.335"),
            Hook(event: "SessionEnd", timeout: 1),
        ]),
        hold: 570,
        // Devin Claude'ning hook'larini ham ishga tushiradi, lekin papkani yubormaydi: u Claude bo'lib ko'rinmasin.
        parse: { $0["cwd"] == nil ? nil : hookEvent($0) },
        answer: hookAnswer)

    /// Codex o'z so'rovini hook tugagandan keyingina ko'rsatadi: terminaldagi odam uzoq kutib qolmasin.
    static let codex = AgentTool(
        id: "codex", name: "Codex", symbol: "chevron.left.forwardslash.chevron.right", ability: .answers, apps: ["com.openai.codex"], command: "codex",
        config: .nested(path: ".codex/hooks.json", unitsPerSecond: 1, hooks: [
            Hook(event: "UserPromptSubmit"),
            Hook(event: "PermissionRequest", asks: true),
            Hook(event: "PostToolUse"),
            Hook(event: "Stop"),
            Hook(event: "Interrupt", timeout: 2),
            Hook(event: "SessionEnd", timeout: 2),
        ]),
        hold: 45, parse: hookEvent, answer: hookAnswer)

    /// Gemini'da ruxsat xabari faqat kuzatish uchun: hook ruxsat bera olmaydi.
    static let gemini = AgentTool(
        id: "gemini", name: "Gemini CLI", symbol: "sparkle", ability: .status, command: "gemini",
        config: .nested(path: ".gemini/settings.json", unitsPerSecond: 1000, hooks: [
            Hook(event: "BeforeAgent"),
            Hook(event: "AfterTool"),
            Hook(event: "Notification", matcher: "ToolPermission"),
            Hook(event: "AfterAgent"),
            Hook(event: "SessionEnd"),
        ]),
        parse: { data in
            let kind: AgentEvent.Kind
            switch data["hook_event_name"] as? String {
            case "BeforeAgent": kind = .working
            case "AfterTool": kind = .used(tool: data["tool_name"] as? String ?? "", input: data["tool_input"] ?? [:])
            case "Notification": kind = .waiting
            case "AfterAgent": kind = .finished
            case "SessionEnd": kind = .ended
            default: return nil
            }
            guard let session = data["session_id"] as? String else { return nil }
            return AgentEvent(session: session, folder: data["cwd"] as? String ?? "", kind: kind)
        })

    /// Ilova, IDE va CLI bitta faylni o'qiydi. Ruxsat so'ralgani haqida hodisa yo'q: PreToolUse har buyruqda, tekshiruvdan
    /// oldin ishlaydi. Shuning uchun faqat holat, kutish esa agent savol berganda ko'rinadi.
    static let antigravity = AgentTool(
        id: "antigravity", name: "Antigravity", symbol: "arrow.up.circle", ability: .status,
        apps: ["com.google.antigravity", "com.google.antigravity-ide"], command: "agy",
        config: .named(path: ".gemini/config/hooks.json", hooks: [
            Hook(event: "PreInvocation"),
            Hook(event: "PreToolUse", matcher: "ask_question"),
            Hook(event: "Stop"),
        ]),
        parse: { data in
            let kind: AgentEvent.Kind
            switch data["hookEventName"] as? String {
            case "PreInvocation": kind = .working
            case "PreToolUse": kind = .waiting
            case "Stop":
                switch data["terminationReason"] as? String ?? "" {
                case "USER_CANCELED": kind = .interrupted
                case "ERROR": kind = .failed(data["error"] as? String ?? "")
                case let reason where reason.hasPrefix("MAX_"): kind = .failed(reason)
                default: kind = .finished
                }
            default: return nil
            }
            guard let conversation = data["conversationId"] as? String else { return nil }
            let root = data["rootConversationId"] as? String ?? ""
            let isSubagent = !root.isEmpty && root != conversation
            // Yordamchi agent tugagani butun ish tugagani emas.
            if isSubagent, data["hookEventName"] as? String == "Stop" { return nil }
            let folder = data["cwd"] as? String ?? ""
            return AgentEvent(session: isSubagent ? root : conversation, agent: isSubagent ? conversation : "",
                              folder: folder.isEmpty ? (data["workspacePaths"] as? [String])?.first ?? "" : folder, kind: kind)
        })

    /// Copilot'ning permissionRequest hook'i har buyruqda, qoidalardan ham oldin ishlaydi: javob bersak har biri to'xtab
    /// qolardi. So'rov haqiqatan chiqqanini notification aytadi.
    static let copilot = AgentTool(
        id: "copilot", name: "Copilot CLI", symbol: "airplane", ability: .status, command: "copilot",
        config: .flat(path: ".copilot/hooks/nowbar.json", hooks: [
            Hook(event: "UserPromptSubmit"),
            Hook(event: "PostToolUse"),
            Hook(event: "notification", matcher: "permission_prompt|elicitation_dialog"),
            Hook(event: "Stop"),
            Hook(event: "ErrorOccurred"),
            Hook(event: "SessionEnd"),
        ]),
        parse: { data in
            // Xabarnoma hodisasi maydonlarni boshqacha nomlaydi.
            guard let session = data["session_id"] as? String ?? data["sessionId"] as? String else { return nil }
            let kind: AgentEvent.Kind
            switch data["hook_event_name"] as? String {
            case "UserPromptSubmit": kind = .working
            case "PostToolUse": kind = .used(tool: data["tool_name"] as? String ?? "", input: data["tool_input"] ?? [:])
            case "Notification": kind = .waiting
            case "Stop": kind = .finished
            case "ErrorOccurred":
                guard data["recoverable"] as? Bool == false else { return nil }
                kind = .failed((data["error"] as? [String: Any])?["message"] as? String ?? "")
            case "SessionEnd": kind = .ended
            default: return nil
            }
            return AgentEvent(session: session, agent: data["agent_id"] as? String ?? "",
                              folder: data["cwd"] as? String ?? "", kind: kind)
        })

    /// Hodisalari Claude Code'niki bilan bir xil shaklda. O'z so'rovini hook tugagandan keyin ko'rsatadi.
    static let qwen = AgentTool(
        id: "qwen", name: "Qwen Code", symbol: "q.circle", ability: .answers, command: "qwen",
        config: .nested(path: ".qwen/settings.json", unitsPerSecond: 1, hooks: [
            Hook(event: "UserPromptSubmit"),
            Hook(event: "PermissionRequest", asks: true),
            Hook(event: "PostToolUse"),
            Hook(event: "PostToolUseFailure"),
            Hook(event: "Notification", matcher: "permission_prompt|idle_prompt"),
            Hook(event: "Stop"),
            Hook(event: "StopFailure"),
            Hook(event: "SessionEnd"),
        ]),
        hold: 45, parse: hookEvent, answer: hookAnswer)

    /// Devin CLI va Devin Desktop (avvalgi Windsurf).
    static let devin = AgentTool(
        id: "devin", name: "Devin", symbol: "wind", ability: .answers, command: "devin",
        config: .nested(path: ".config/devin/config.json", unitsPerSecond: 1, hooks: [
            Hook(event: "UserPromptSubmit"),
            Hook(event: "PermissionRequest", asks: true),
            Hook(event: "PostToolUse"),
            Hook(event: "Stop"),
            Hook(event: "SessionEnd"),
        ]),
        hold: 45, parse: hookEvent,
        answer: { $0 ? ["decision": "approve"] : ["decision": "block", "reason": "Denied by the user in NowBar."] })

    /// Amp plagini ruxsat so'ralganini bilmaydi: faqat ishlayapti va tugadi.
    static let amp = AgentTool(
        id: "amp", name: "Amp", symbol: "bolt", ability: .status, command: "amp",
        config: .plugin(path: ".config/amp/plugins/nowbar.ts", text: AgentFiles.ampPluginText), parse: pluginEvent)

    static let opencode = AgentTool(
        id: "opencode", name: "OpenCode", symbol: "terminal", ability: .answers, apps: ["ai.opencode.desktop"], command: "opencode",
        config: .plugin(path: ".config/opencode/plugins/nowbar.js", text: AgentFiles.pluginText),
        hold: 570, parse: pluginEvent,
        answer: { ["reply": $0 ? "once" : "reject"] })

    /// Cursor'ning ruxsat hook'lari har buyruqda ishlaydi, "so'rov chiqdi" degan hodisasi yo'q: faqat tugaganini aytamiz.
    static let cursor = AgentTool(
        id: "cursor", name: "Cursor", symbol: "cursorarrow", ability: .finish, apps: ["com.todesktop.230313mzl4w4u92"], command: "cursor-agent",
        config: .flat(path: ".cursor/hooks.json", hooks: [Hook(event: "stop")]),
        parse: { data in
            guard data["hook_event_name"] as? String == "stop", let session = data["conversation_id"] as? String
            else { return nil }
            let kind: AgentEvent.Kind
            switch data["status"] as? String {
            case "completed": kind = .finished
            case "error": kind = .failed("")
            default: kind = .idle
            }
            return AgentEvent(session: session, folder: (data["workspace_roots"] as? [String])?.first ?? "", kind: kind)
        })

    /// O'zimizning plaginlar yuboradigan hodisa.
    private static func pluginEvent(_ data: [String: Any]) -> AgentEvent? {
        let kind: AgentEvent.Kind
        switch data["event"] as? String {
        case "working": kind = .working
        case "ask": kind = .ask(tool: data["tool"] as? String ?? "", input: data["input"] ?? [:])
        case "finished": kind = .finished
        case "failed": kind = .failed(data["error"] as? String ?? "")
        case "idle": kind = .idle
        case "ended": kind = .ended
        default: return nil
        }
        guard let session = data["session"] as? String else { return nil }
        return AgentEvent(session: session, folder: data["cwd"] as? String ?? "", kind: kind)
    }

    /// Claude Code va Codex hodisalari bir xil shaklda.
    private static func hookEvent(_ data: [String: Any]) -> AgentEvent? {
        // Cursor Claude hook'larini ham ishga tushira oladi: bitta tugash ikki marta ko'rinmasin.
        guard data["cursor_version"] == nil, let session = data["session_id"] as? String else { return nil }
        let tool = data["tool_name"] as? String ?? ""
        let input = data["tool_input"] ?? [:]
        let kind: AgentEvent.Kind
        switch data["hook_event_name"] as? String {
        case "UserPromptSubmit": kind = .working
        // Bularga "ha" ning o'zi yetmaydi, tanlov terminalda qilinadi.
        case "PermissionRequest" where ["AskUserQuestion", "ExitPlanMode", "ask_user_question", "exit_plan_mode"].contains(tool): kind = .waiting
        case "PermissionRequest": kind = .ask(tool: tool, input: input)
        case "PostToolUse", "PostToolUseFailure": kind = .used(tool: tool, input: input)
        case "Notification": kind = data["notification_type"] as? String == "idle_prompt" ? .idle : .waiting
        case "Stop": kind = .finished
        case "StopFailure": kind = .failed(data["error"] as? String ?? "")
        case "Interrupt": kind = .interrupted
        case "SessionEnd": kind = .ended
        default: return nil
        }
        return AgentEvent(session: session, agent: data["agent_id"] as? String ?? "",
                          folder: data["cwd"] as? String ?? "", kind: kind)
    }

    private static func hookAnswer(_ allow: Bool) -> [String: Any] {
        let decision = allow ? ["behavior": "allow"] : ["behavior": "deny", "message": "Denied by the user in NowBar."]
        return ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision]]
    }
}

extension AgentTool {
    /// GUI ilovaning PATH'i terminalnikidan qisqa: buyruq odatda o'rnatiladigan joylardan qidiriladi.
    static func path(of command: String, home: URL) -> String? {
        let manager = FileManager.default
        func versions(_ folder: String, _ rest: String) -> [String] {
            let folder = home.appendingPathComponent(folder)
            let names = (try? manager.contentsOfDirectory(atPath: folder.path)) ?? []
            return names.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
                .map { folder.appendingPathComponent($0 + rest).path }
        }
        let folders = [".local/bin", ".claude/local", ".opencode/bin", ".bun/bin", ".npm-global/bin", ".volta/bin", ".cargo/bin",
                       "Library/pnpm", ".asdf/shims", ".local/share/mise/shims", "bin", ".yarn/bin", ".nix-profile/bin"].map { home.appendingPathComponent($0).path }
            + ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/run/current-system/sw/bin"]
            + versions(".nvm/versions/node", "/bin") + versions(".local/share/fnm/node-versions", "/installation/bin")
        return folders.lazy.map { $0 + "/" + command }.first(where: manager.isExecutableFile)
    }

    var app: URL? { apps.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first }

    var appName: String? { app.map { $0.deletingPathExtension().lastPathComponent } }

    /// Shu Mac'da bormi: terminal buyrug'i yoki Mac ilovasi. Sozlama papkasi yetmaydi, u o'chirilgandan keyin ham qoladi.
    func isPresent(home: URL) -> Bool {
        if Self.path(of: command, home: home) != nil { return true }
        guard id == Self.claude.id else { return app != nil }
        // Claude ilovasining o'zi agent emas: ichidagi Claude Code bir marta ochilgandagina yuklanadi.
        return app != nil && FileManager.default.fileExists(
            atPath: home.appendingPathComponent("Library/Application Support/Claude/claude-code").path)
    }
}

// MARK: - Hook skripti va plagin

/// Asboblar chaqiradigan fayllar. Ilova ichida emas, doimiy joyda turadi: ilova ko'chsa ham sozlamadagi yo'l buzilmaydi.
struct AgentFiles {
    /// Faqat foydalanuvchining o'ziga ochiq papka (0700): socket, skript, zaxira nusxalar.
    let folder: URL
    /// Asboblarning sozlamalari shu papkaga nisbatan topiladi (testlarda vaqtinchalik papka).
    let home: URL

    static let real = AgentFiles(
        folder: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/NowBar/agents"),
        home: FileManager.default.homeDirectoryForCurrentUser)

    var socket: URL { folder.appendingPathComponent("socket") }
    var script: URL { folder.appendingPathComponent("hook") }
    var backups: URL { folder.appendingPathComponent("backups") }

    /// Codex ishonchni buyruq matniga bog'laydi: format relizdan relizga o'zgarmasin.
    func command(_ tool: AgentTool, asks: Bool) -> String {
        Self.quoted(script.path) + " " + tool.id + (asks ? " ask" : " note")
    }

    func isOurs(_ command: String) -> Bool { command.hasPrefix(Self.quoted(script.path) + " ") }

    private static func quoted(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    func prepare() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let text = Data(Self.scriptText(socket: socket.path).utf8)
        if (try? Data(contentsOf: script)) != text { try text.write(to: script, options: .atomic) }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    }

    /// Hodisani island'ga uzatadi. Har qanday nosozlikda hech narsa yozmaydi va 0 bilan chiqadi: asbob o'z so'rovini
    /// ko'rsataveradi. 2 bilan chiqish mumkin emas, asboblar uni "taqiqlandi" deb tushunadi (perl'da `die` 2 berishi mumkin).
    static func scriptText(socket: String) -> String {
        let path = socket.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        return #"""
        #!/usr/bin/perl
        # NowBar: tells the island what a coding agent is doing. Prints a decision only after a click in the island.
        # Any problem means no output and exit code 0, so the agent continues with its own prompt.
        use Socket;
        END { print STDOUT '{}' if $ARGV[0] eq 'antigravity'; $? = 0 } # it logs an error when a hook prints nothing
        $SIG{PIPE} = 'IGNORE';
        $SIG{ALRM} = sub { die };
        open(STDERR, '>', '/dev/null');
        eval {
            my ($tool, $kind) = @ARGV;
            my $parent = getppid;
            my ($body, $size, $limit) = ('', 0, \#(AgentServer.limit));
            binmode STDIN;
            binmode STDOUT;
            alarm 2;
            while (my $n = sysread(STDIN, my $part, 65536)) {
                $size += $n;
                $body .= $part if $size <= $limit;
            }
            exit if !$size || $size > $limit;
            alarm 2;
            socket(my $s, PF_UNIX, SOCK_STREAM, 0) or exit;
            connect($s, sockaddr_un('\#(path)')) or exit;
            my $message = "nowbar1 $tool $kind $parent $size\n$body";
            while (length $message) {
                my $n = syswrite($s, $message) or exit;
                substr($message, 0, $n) = '';
            }
            alarm($kind eq 'ask' ? 600 : 1);
            my $reply = '';
            while (1) {
                my $ready = '';
                vec($ready, fileno $s, 1) = 1;
                my $count = select($ready, undef, undef, 1);
                exit if getppid != $parent;
                next if $count < 1;
                sysread($s, my $part, 65536) or last;
                $reply .= $part;
            }
            syswrite(STDOUT, $2) if $reply =~ /\A(\d+)\n(.+)\z/s && length($2) == $1;
        };
        """# + "\n"
    }

    static let pluginMark = "// NowBar plugin."

    /// Amp plagini. Bun ichida ishlaydi, har bir xabar alohida ulanish.
    static func ampPluginText(socket: String) -> String {
        let path = JSONValue.string(socket).render(indent: "", unit: "")
        return pluginMark + #"""
         Shows Amp threads in the island; remove it in NowBar settings.
        import net from "node:net"

        let queue = Promise.resolve()

        // In order, and any problem is silent: Amp never waits for the island.
        function send(event, session, extra = {}) {
          const body = Buffer.from(JSON.stringify({ event, session, cwd: process.cwd(), ...extra }))
          queue = queue.then(() => new Promise((done) => {
            const socket = net.connect(\#(path))
            socket.setTimeout(1000, () => socket.destroy())
            socket.on("error", () => {})
            socket.on("close", done)
            socket.on("connect", () => {
              socket.write(`nowbar1 amp note ${process.pid} ${body.length}\n`)
              socket.write(body)
            })
          }))
        }

        export default function (amp) {
          amp.on("agent.start", (event) => { send("working", event.thread.id) })
          amp.on("agent.end", (event) => {
            send({ done: "finished", error: "failed" }[event.status] ?? "idle", event.thread.id)
          })
        }
        """# + "\n"
    }

    /// OpenCode plagini. 1.x funksiya kutadi, 2.x obyekt: qaysi biri ekanini `@opencode/plugin` borligidan bilamiz.
    static func pluginText(socket: String) -> String {
        let path = JSONValue.string(socket).render(indent: "", unit: "")
        return pluginMark + #"""
         Shows OpenCode sessions in the island; remove it in NowBar settings.
        import net from "node:net"

        const SOCKET = \#(path)
        const folders = new Map(), parents = new Map(), busy = new Set(), inputs = new Map(), asks = new Map()
        let queue = Promise.resolve()

        const root = (id) => {
          for (let i = 0; i < 20 && parents.get(id); i++) id = parents.get(id)
          return id
        }

        // One message, one connection. Any problem is silent: OpenCode keeps its own prompt.
        function open(kind, payload, onReply) {
          const body = Buffer.from(JSON.stringify(payload))
          let reply = Buffer.alloc(0)
          const socket = net.connect(SOCKET)
          socket.unref()
          socket.on("error", () => {})
          socket.on("connect", () => {
            socket.write(`nowbar1 opencode ${kind} ${process.pid} ${body.length}\n`)
            socket.write(body)
          })
          socket.on("data", (part) => (reply = Buffer.concat([reply, part])))
          socket.on("end", () => {
            const line = reply.indexOf(10)
            const text = reply.subarray(line + 1)
            if (line < 1 || text.length !== Number(reply.subarray(0, line).toString())) return
            try { onReply?.(JSON.parse(text.toString()).reply) } catch {}
          })
          return socket
        }

        function send(event, session, extra = {}) {
          const payload = { event, session: root(session), cwd: folders.get(root(session)) ?? folders.get(""), ...extra }
          // In order: the next message leaves after the island has taken this one.
          queue = queue.then(() => new Promise((done) => {
            const socket = open("note", payload)
            socket.setTimeout(1000, () => socket.destroy())
            socket.on("close", done)
          }))
        }

        function started(id) {
          if (parents.get(id) || busy.has(id)) return
          busy.add(id)
          send("working", id)
        }

        function stopped(id, event, extra) {
          if (busy.delete(id)) send(event, id, extra)
        }

        function ask(id, request, tool, input, reply) {
          asks.set(id, null)
          queue = queue.then(() => {
            if (!asks.has(id)) return // answered already
            const payload = { event: "ask", session: root(request.sessionID), tool, input,
                              cwd: folders.get(root(request.sessionID)) ?? folders.get("") }
            asks.set(id, open("ask", payload, (answer) => {
              if (answer === "once" || answer === "reject") Promise.resolve(reply(answer)).catch(() => {})
            }))
          })
        }

        // Answered in the terminal: closing the connection removes the request from the island.
        // Yordamchi seans o'chsa asosiysi ishlayveradi.
        function ended(id) {
          busy.delete(id)
          if (!parents.delete(id)) send("ended", id)
        }

        function answered(id) {
          asks.get(id)?.destroy()
          asks.delete(id)
        }

        function known(info) {
          if (info?.parentID) parents.set(info.id, info.parentID)
          if (info?.directory) folders.set(info.id, info.directory)
        }

        async function v1({ client, directory }) {
          folders.set("", directory)
          return {
            event: async ({ event }) => {
              const p = event.properties ?? {}
              switch (event.type) {
                case "session.created":
                case "session.updated": return known(p.info)
                case "session.status":
                  if (p.status?.type === "busy") started(p.sessionID)
                  if (p.status?.type === "idle") stopped(p.sessionID, "finished")
                  return
                case "session.idle": return stopped(p.sessionID, "finished")
                case "session.error":
                  if (p.error?.name === "MessageAbortedError") return stopped(p.sessionID, "idle")
                  return stopped(p.sessionID, "failed", { error: p.error?.data?.message ?? p.error?.name ?? "" })
                case "session.deleted": return ended(p.info?.id)
                case "message.part.updated":
                  if (p.part?.type !== "tool") return
                  if (p.part.state?.status === "running") inputs.set(p.part.callID, p.part.state.input)
                  else inputs.delete(p.part.callID)
                  return
                case "permission.asked": {
                  const input = { ...inputs.get(p.tool?.callID), patterns: p.patterns, ...p.metadata }
                  return ask(p.id, p, p.permission, input, (response) => client.postSessionIdPermissionsPermissionId({
                    path: { id: p.sessionID, permissionID: p.id }, body: { response } }))
                }
                case "permission.replied": return answered(p.requestID ?? p.permissionID)
              }
            },
          }
        }

        const v2 = {
          id: "nowbar",
          setup(ctx) {
            folders.set("", ctx.location.directory)
            const stop = new AbortController()
            void (async () => {
              for await (const event of ctx.event.subscribe({ signal: stop.signal })) {
                const d = event.data ?? {}
                switch (event.type) {
                  case "session.created": known({ id: d.sessionID, ...d.info, ...d }); break
                  case "session.execution.started": started(d.sessionID); break
                  case "session.execution.succeeded": stopped(d.sessionID, "finished"); break
                  case "session.execution.interrupted": stopped(d.sessionID, "idle"); break
                  case "session.execution.failed": stopped(d.sessionID, "failed", { error: d.error?.message ?? "" }); break
                  case "session.deleted": ended(d.sessionID); break
                  case "permission.asked":
                    ask(d.id, d, d.action, { resources: d.resources, message: d.message, ...d.metadata }, (decision) =>
                      ctx.permission.reply({ sessionID: d.sessionID, requestID: d.id, decision }))
                    break
                  case "permission.replied": answered(d.requestID); break
                }
              }
            })().catch(() => {})
            return () => stop.abort()
          },
        }

        let isV2 = false
        try { isV2 = Boolean(await import("@opencode/plugin")) } catch {}
        export default isV2 ? v2 : v1
        """# + "\n"
    }
}

// MARK: - Socket

/// Faqat shu foydalanuvchi ulana oladigan Unix socket. Tarmoq porti ochilmaydi.
final class AgentServer {
    /// Bitta xabarning eng katta hajmi, kattasi umuman uzatilmaydi.
    static let limit = 4 * 1024 * 1024
    private static let maxLinks = 64

    /// Bitta ulanish: so'rov javobini kutib ochiq turadi.
    final class Link {
        private let fd: Int32
        private let queue: DispatchQueue
        private var source: DispatchSourceRead?
        fileprivate var buffer = Data()
        fileprivate var taken = false
        fileprivate var onData: (Link) -> Void = { _ in }
        fileprivate var onClose: (Link) -> Void = { _ in }
        /// Asbob ulanishni o'zi uzdi: so'rovga terminalda javob berildi yoki asbob yopildi. Main'da chaqiriladi.
        var onGone: () -> Void = {}

        fileprivate init(fd: Int32, queue: DispatchQueue) {
            self.fd = fd
            self.queue = queue
        }

        fileprivate func listen() {
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.read() }
            source.setCancelHandler { [fd] in Darwin.close(fd) }
            self.source = source
            source.resume()
        }

        private func read() {
            guard source != nil else { return }
            var part = [UInt8](repeating: 0, count: 65536)
            let n = Darwin.read(fd, &part, part.count)
            if n < 0, errno == EAGAIN || errno == EINTR { return }
            guard n > 0 else {
                shut()
                DispatchQueue.main.async { self.onGone() }
                return
            }
            guard !taken else { return } // xabar olingan, ortiqchasi kerak emas
            buffer.append(contentsOf: part[0..<n])
            onData(self)
        }

        fileprivate func shut() {
            guard let source else { return }
            source.cancel()
            self.source = nil
            onClose(self)
        }

        /// Javobni yuboradi (nil - javobsiz qo'yib yuboradi: asbob o'z so'rovini ko'rsatadi).
        func finish(_ reply: Data? = nil) {
            queue.async { [self] in
                guard source != nil else { return }
                if let reply {
                    let framed = Data("\(reply.count)\n".utf8) + reply
                    _ = framed.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
                }
                shut()
            }
        }
    }

    struct Message {
        let tool: String
        let asks: Bool
        let pid: pid_t
        let body: [String: Any]
        let link: Link
    }

    /// Main'da, kelish tartibida chaqiriladi.
    var onMessage: (Message) -> Void = { _ in }

    private let path: String
    private let queue = DispatchQueue(label: "nowbar.agents")
    private var source: DispatchSourceRead?
    private var links: [ObjectIdentifier: Link] = [:]

    init(path: String) { self.path = path }

    /// Papka 0700 bo'lishi shart (`AgentFiles.prepare`).
    func start() -> Bool {
        guard source == nil else { return true }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return false }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        unlink(path) // ilova qulagan bo'lsa eskisi qolib ketadi
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 32) == 0 else {
            close(fd)
            return false
        }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.accept(fd) }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
        return true
    }

    func stop() {
        guard let source else { return }
        source.cancel()
        self.source = nil
        unlink(path)
        // sync: ilova yopilayotganda ham kutib turgan skriptlar darhol qo'yib yuborilsin.
        queue.sync { links.values.forEach { $0.shut() } }
    }

    private func accept(_ server: Int32) {
        let fd = Darwin.accept(server, nil, nil)
        guard fd >= 0 else { return }
        var user = uid_t(), group = gid_t(), on: Int32 = 1
        guard getpeereid(fd, &user, &group) == 0, user == getuid(), links.count < Self.maxLinks else {
            close(fd)
            return
        }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        // Uzilgan ulanishga yozish ilovani SIGPIPE bilan o'chirib yubormasin.
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let link = Link(fd: fd, queue: queue)
        links[ObjectIdentifier(link)] = link
        link.onClose = { [weak self] in self?.links[ObjectIdentifier($0)] = nil }
        link.onData = { [weak self] in self?.take($0) }
        link.listen()
        queue.asyncAfter(deadline: .now() + 5) { [weak link] in
            if let link, !link.taken { link.shut() } // xabarini oxirigacha yubormadi
        }
    }

    /// "nowbar1 <asbob> ask|note <pid> <hajm>\n" va JSON.
    private func take(_ link: Link) {
        guard let end = link.buffer.firstIndex(of: 10) else {
            if link.buffer.count > 200 { link.shut() }
            return
        }
        let head = String(decoding: link.buffer[..<end], as: UTF8.self).split(separator: " ")
        guard head.count == 5, head[0] == "nowbar1", let pid = pid_t(head[3]), let size = Int(head[4]),
              (1...Self.limit).contains(size) else { return link.shut() }
        let body = link.buffer[(end + 1)...]
        guard body.count >= size else { return }
        guard body.count == size, let json = try? JSONSerialization.jsonObject(with: Data(body)) as? [String: Any]
        else { return link.shut() }
        link.taken = true
        link.buffer = Data()
        // Oraliq qobiq (sh -c) hali tirik: undan yuqoridagi asbobning o'zini hozir topamiz.
        let message = Message(tool: String(head[1]), asks: head[2] == "ask", pid: AgentProcess.tool(pid),
                              body: json, link: link)
        DispatchQueue.main.async { self.onMessage(message) }
        if !message.asks { link.shut() }
    }
}

/// Jarayonlar daraxti: asbob qaysi terminal ichida ishlayotganini topadi. Ruxsat talab qilmaydi.
enum AgentProcess {
    private static let shells: Set = ["sh", "bash", "zsh", "dash", "fish"]

    private static func info(_ pid: pid_t) -> (parent: pid_t, name: String)? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard pid > 1, proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return nil }
        let name = withUnsafeBytes(of: info.pbsi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return (pid_t(info.pbsi_ppid), name)
    }

    static func tool(_ pid: pid_t) -> pid_t {
        guard let info = info(pid), shells.contains(info.name) else { return pid }
        return info.parent
    }

    /// Hodisada papka bo'lmasa: asbob qaysi papkada ishlayapti.
    static func folder(of pid: pid_t) -> String {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard pid > 1, proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return "" }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path == "/" ? "" : path
    }

    /// Asbob shu buyruqni ishga tushirganmi. Qobiq qo'shtirnoqlarni o'zgartiradi, shuning uchun faqat harf va raqamlar solishtiriladi.
    static func isRunning(_ command: String, under parent: pid_t) -> Bool {
        func plain(_ text: String) -> String { String(text.unicodeScalars.filter(CharacterSet.alphanumerics.contains)) }
        let wanted = plain(command)
        guard !wanted.isEmpty else { return false }
        var children = [pid_t](repeating: 0, count: 512)
        let count = proc_listchildpids(parent, &children, Int32(children.count * MemoryLayout<pid_t>.size))
        return children.prefix(Int(max(0, count))).contains { plain(arguments(of: $0)).contains(wanted) }
    }

    /// Faqat argumentlar: xotirada ulardan keyin turgan muhit o'zgaruvchilari o'qilmaydi.
    private static func arguments(of pid: pid_t) -> String {
        var name = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > 4 else { return "" }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &bytes, &size, nil, 0) == 0, size > 4 else { return "" }
        let total = bytes.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        // Soni, dastur yo'li, to'ldiruvchi nollar, keyin argumentlar.
        let rest = bytes[4..<size].drop { $0 != 0 }.drop { $0 == 0 }
        return rest.split(separator: 0, omittingEmptySubsequences: false).prefix(max(0, total))
            .map { String(decoding: $0, as: UTF8.self) }.joined(separator: " ")
    }

    /// Asbob ishlayotgan oyna egasi: Terminal, iTerm, VS Code... tmux ichida bo'lsa topilmaydi.
    static func app(of pid: pid_t) -> NSRunningApplication? {
        var pid = pid
        for _ in 0..<12 {
            if let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular { return app }
            guard let info = info(pid) else { return nil }
            pid = info.parent
        }
        return nil
    }
}

// MARK: - Seanslar

struct AgentSession: Identifiable {
    enum State: Int { case waiting, working, failed, done }
    let id: String
    let tool: AgentTool
    var folder: String
    var state: State
    var error = ""
    var pid: pid_t
    var changed = Date()

    var project: String { (folder as NSString).lastPathComponent }
}

struct AgentRequest: Identifiable {
    let id = UUID()
    let session: String
    let agent: String
    let tool: AgentTool
    let folder: String
    let pid: pid_t
    let action: String
    /// Asbob yuborgan hamma narsa: ko'rinmagan narsaga ruxsat berilmasin.
    let detail: String
    fileprivate let key: String
    fileprivate let link: AgentServer.Link?
}

/// Hamma asboblarning holati. Faqat main'da ishlatiladi.
final class AgentCenter: ObservableObject {
    /// Bundan uzun so'rov island'da o'qib bo'lmaydi: terminalda javob beriladi.
    static let detailLimit = 20_000
    private static let keptSessions = 12

    @Published private(set) var sessions: [AgentSession] = []
    /// Navbat: birinchisi ko'rsatiladi.
    @Published private(set) var requests: [AgentRequest] = [] {
        didSet {
            for (id, source) in starts where !requests.contains(where: { $0.id == id }) {
                source.cancel()
                starts[id] = nil
            }
        }
    }

    var post: (Notice) -> Void = { _ in }
    var onHeard: (AgentTool) -> Void = { _ in }
    var onEvent: (AgentTool) -> Void = { _ in }
    private var processes: [pid_t: DispatchSourceProcess] = [:]
    private var starts: [UUID: DispatchSourceProcess] = [:]

    func receive(_ message: AgentServer.Message) {
        guard let tool = AgentTool.all.first(where: { $0.id == message.tool }), var event = tool.parse(message.body) else {
            return message.link.finish()
        }
        if event.folder.isEmpty { event.folder = AgentProcess.folder(of: message.pid) }
        onHeard(tool)
        onEvent(tool)
        let id = tool.id + ":" + event.session
        if case .ended = event.kind {
            message.link.finish()
            return remove { $0.id == id }
        }
        let old = sessions.first { $0.id == id }
        var session = old ?? AgentSession(id: id, tool: tool, folder: event.folder, state: .done, pid: message.pid)
        // Agent ishlayotganda papkani almashtirishi mumkin, loyiha esa seans boshlangan joyda qoladi.
        if session.folder.isEmpty { session.folder = event.folder }
        session.pid = message.pid
        session.changed = Date()

        // Asosiy navbat tugasa ham orqa fondagi yordamchi agent ruxsat kutib turgan bo'lishi mumkin.
        let isDone: (AgentRequest) -> Bool = { $0.session == id && $0.agent == event.agent }
        switch event.kind {
        case .working:
            dismiss(isDone)
            session.state = .working
        case .ask(let action, let input):
            let detail = Self.describe(input)
            guard message.asks, detail.count <= Self.detailLimit else {
                message.link.finish()
                session.state = .waiting
                break
            }
            let request = AgentRequest(session: id, agent: event.agent, tool: tool, folder: event.folder, pid: message.pid,
                                       action: Self.visible(action), detail: detail,
                                       key: Self.key(action, input), link: message.link)
            session.state = .working // so'rov o'zi alohida ko'rinadi, javobdan keyin ish davom etadi
            message.link.onGone = { [weak self] in self?.withdrawn(request.id) }
            requests.append(request)
            if let command = (input as? [String: Any])?["command"] as? String { watchStart(of: command, request) }
            DispatchQueue.main.asyncAfter(deadline: .now() + tool.hold) { [weak self] in self?.release(request.id) }
        case .waiting:
            // Claude island'da turgan so'rov haqida ham alohida eslatma yuboradi.
            guard !requests.contains(where: { $0.session == id }) else { break }
            session.state = .waiting
        case .used(let action, let input):
            let key = Self.key(action, input)
            if let request = requests.first(where: { $0.session == id && $0.agent == event.agent && $0.key == key }) {
                dismiss { $0.id == request.id }
            }
            // Yordamchi agent asosiy navbat tugagandan keyin ham ishlayverishi mumkin.
            if event.agent.isEmpty || session.state == .waiting { session.state = .working }
        case .finished:
            dismiss(isDone)
            session.state = .done
        case .failed(let error):
            dismiss(isDone)
            session.state = .failed
            session.error = Self.visible(error)
        case .idle:
            dismiss(isDone)
            session.state = .done
        case .interrupted:
            dismiss { $0.session == id }
            session.state = .done
        case .ended: break
        }
        message.link.finishUnlessWaiting(in: requests)
        store(session)
        announce(event.kind, session, before: old?.state)
    }

    /// Islanddagi tugma. `id` - tugma bosilganda ko'rinib turgan so'rov.
    func answer(_ id: UUID, allow: Bool) {
        guard let request = requests.first(where: { $0.id == id }) else { return }
        request.link?.finish(try? JSONSerialization.data(withJSONObject: request.tool.answer(allow)))
        requests.removeAll { $0.id == id }
    }

    /// Javobsiz qaytaradi: asbob o'z so'rovini terminalda ko'rsatadi.
    func release(_ id: UUID) {
        guard let request = requests.first(where: { $0.id == id }) else { return }
        dismiss { $0.id == id }
        if let index = sessions.firstIndex(where: { $0.id == request.session }) { sessions[index].state = .waiting }
        sort()
    }

    func clear() {
        dismiss { _ in true }
        sessions = []
        processes.values.forEach { $0.cancel() }
        processes = [:]
    }

    func showDemo(waiting: Bool) {
        clear()
        sessions = [
            AgentSession(id: "a", tool: .claude, folder: "/Users/me/Projects/shop-api", state: .working, pid: 0),
            AgentSession(id: "b", tool: .codex, folder: "/Users/me/Projects/landing", state: .waiting, pid: 0),
            AgentSession(id: "c", tool: .opencode, folder: "/Users/me/Projects/notes", state: .done, pid: 0),
        ]
        guard waiting else { return }
        let input: [String: Any] = ["command": "npm run migrate -- --env staging && npm test -- --coverage",
                                    "description": "Run migrations, then the tests"]
        requests = (0..<2).map { _ in
            AgentRequest(session: "a", agent: "", tool: .claude, folder: "/Users/me/Projects/shop-api", pid: 0,
                         action: "Bash", detail: Self.describe(input), key: "", link: nil)
        }
    }

    private func withdrawn(_ id: UUID) { requests.removeAll { $0.id == id } }

    private func dismiss(_ match: (AgentRequest) -> Bool) {
        requests.filter(match).forEach { $0.link?.finish() }
        if requests.contains(where: match) { requests.removeAll(where: match) }
    }

    private func remove(_ match: (AgentSession) -> Bool) {
        let gone = Set(sessions.filter(match).map(\.id))
        dismiss { gone.contains($0.session) }
        if !gone.isEmpty { sessions.removeAll { gone.contains($0.id) } }
        forgetProcesses()
    }

    /// Birinchisi yopiq island'da va bosh sahifada ko'rinadi: kutayotgani oldinda.
    private func sort() {
        sessions.sort { ($0.state.rawValue, $1.changed) < ($1.state.rawValue, $0.changed) }
    }

    private func store(_ session: AgentSession) {
        sessions.removeAll { $0.id == session.id }
        sessions.append(session)
        sort()
        if sessions.count > Self.keptSessions, let old = sessions.lastIndex(where: { $0.state == .done }) {
            sessions.remove(at: old)
        }
        watch(session.pid)
        forgetProcesses()
    }

    /// Terminal oynasi yopilsa asbob "tugadim" deb ulgurmaydi: jarayon tugaganini tizim aytadi, so'rab turilmaydi.
    private func watch(_ pid: pid_t) {
        guard pid > 1, processes[pid] == nil, kill(pid, 0) == 0 else { return }
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in self?.remove { $0.pid == pid } }
        source.resume()
        processes[pid] = source
    }

    /// Claude Code terminalda "ha" deyilganini aytmaydi: hook kutib turaveradi, keyingi hodisa esa buyruq tugagach keladi.
    /// Shuning uchun buyruqning o'zi ishga tushganini kuzatamiz. Xato topilsa ham zarari yo'q: javob terminalda beriladi.
    private func watchStart(of command: String, _ request: AgentRequest) {
        guard request.pid > 1 else { return }
        let source = DispatchSource.makeProcessSource(identifier: request.pid, eventMask: .fork, queue: .main)
        source.setEventHandler { [weak self] in
            // Yangi jarayon buyruqni olguncha biroz vaqt o'tadi.
            for delay in [0.05, 0.4] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    guard let self, self.requests.contains(where: { $0.id == request.id }),
                          AgentProcess.isRunning(command, under: request.pid) else { return }
                    self.dismiss { $0.id == request.id }
                }
            }
        }
        source.resume()
        starts[request.id] = source
    }

    private func forgetProcesses() {
        for (pid, source) in processes where !sessions.contains(where: { $0.pid == pid }) {
            source.cancel()
            processes[pid] = nil
        }
    }

    private func announce(_ kind: AgentEvent.Kind, _ session: AgentSession, before: AgentSession.State?) {
        switch kind {
        case .ask, .waiting:
            // Terminaldagi so'rov haqida bir marta aytiladi, eslatmasi takrorlamaydi.
            let asked = requests.contains { $0.session == session.id }
            guard session.state == .waiting ? before != .waiting : asked else { return }
            if case .waiting = kind, asked { return }
            post(Notice(duration: 8, page: "agents", waits: true, isCurrent: { [weak self] in
                guard let self else { return false }
                return self.requests.contains { $0.session == session.id }
                    || self.sessions.contains { $0.id == session.id && $0.state == .waiting }
            }))
        case .finished where requests.isEmpty: // so'rov ko'rinib turgan bo'lsa uni yopib qo'ymasin
            post(Notice(symbol: "checkmark.circle.fill", tint: .green, title: L.agentDone(session.tool.name),
                        text: session.project))
        case .failed where requests.isEmpty:
            post(Notice(symbol: "exclamationmark.triangle.fill", tint: .orange, title: L.agentFailed(session.tool.name),
                        text: [session.project, session.error].filter { !$0.isEmpty }.joined(separator: " · ")))
        default: break
        }
    }

    // MARK: So'rov matni

    private static func key(_ action: String, _ input: Any) -> String {
        action + "\n" + json(input, pretty: false)
    }

    private static func json(_ value: Any, pretty: Bool) -> String {
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]
        if pretty { options.insert(.prettyPrinted) }
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: options) else { return "\(value)" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Avval eng muhimi (buyruq yoki fayl) o'zicha, keyin qolgan hamma maydonlar nomi bilan. Hech narsa tashlab ketilmaydi.
    static func describe(_ input: Any) -> String {
        guard let fields = input as? [String: Any] else { return visible((input as? String) ?? json(input, pretty: true)) }
        let first = ["command", "file_path", "filepath", "path", "url", "pattern"].first { fields[$0] is String }
        var lines: [String] = []
        if let first, let value = fields[first] as? String { lines.append(value) }
        for (name, value) in fields.sorted(by: { $0.key < $1.key }) where name != first {
            let text = (value as? String) ?? json(value, pretty: true)
            lines.append(name + ":" + (text.contains("\n") ? "\n" : " ") + text)
        }
        return visible(lines.joined(separator: "\n"))
    }

    /// Ko'rinmas va yo'nalishni o'zgartiruvchi belgilar matnni boshqacha ko'rsatib aldamasin.
    static func visible(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control where scalar != "\n" && scalar != "\t", .format, .lineSeparator, .paragraphSeparator, .privateUse:
                result.append(contentsOf: "\u{27E8}U+\(String(scalar.value, radix: 16, uppercase: true))\u{27E9}".unicodeScalars)
            default: result.append(scalar)
            }
        }
        return String(result)
    }
}

private extension AgentServer.Link {
    /// Javob kutayotgan so'rovdan boshqa har qanday ulanish darhol qo'yib yuboriladi.
    func finishUnlessWaiting(in requests: [AgentRequest]) {
        if !requests.contains(where: { $0.link === self }) { finish() }
    }
}

// MARK: - Asboblarning sozlama fayllari

/// Kalitlari tartibini saqlaydigan JSON, faqat o'zimiz yozadigan qism uchun.
enum JSONValue {
    case object([(String, JSONValue)]), array([JSONValue]), string(String), number(Int)

    /// `unit` bo'sh bo'lsa bitta qatorda.
    func render(indent: String, unit: String) -> String {
        let inner = indent + unit
        let (open, close) = unit.isEmpty ? ("", "") : ("\n" + inner, "\n" + indent)
        switch self {
        case .number(let n): return String(n)
        case .string(let s):
            let data = try? JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes])
            return String(decoding: data ?? Data(), as: UTF8.self)
        case .array(let items):
            return "[" + open + items.map { $0.render(indent: inner, unit: unit) }.joined(separator: "," + (open.isEmpty ? " " : open)) + close + "]"
        case .object(let members):
            let items = members.map { JSONValue.string($0).render(indent: "", unit: "") + ": " + $1.render(indent: inner, unit: unit) }
            return "{" + open + items.joined(separator: "," + (open.isEmpty ? " " : open)) + close + "}"
        }
    }
}

/// JSON matni va undagi har bir qismning o'rni. Tahrir faqat kerakli joyga tegadi: foydalanuvchining formati,
/// kalitlar tartibi va qolgan hamma narsa baytma-bayt saqlanadi.
struct JSONText {
    struct Invalid: Error {}
    enum Kind { case object([(key: String, node: Node)]), array([Node]), scalar }
    /// Obyekt a'zosida `outer` kalitdan boshlanadi.
    struct Node { var outer: Range<Int>; let range: Range<Int>; let kind: Kind }

    private(set) var bytes: [UInt8]
    private(set) var root: Node

    init(_ data: Data) throws {
        // To'g'riligini tizim tekshiradi, bu yerda faqat o'rinlar topiladi.
        guard try JSONSerialization.jsonObject(with: data) is [String: Any] else { throw Invalid() }
        bytes = Array(data)
        var at = 0
        root = try Self.scan(bytes, &at, depth: 0)
        guard case .object = root.kind else { throw Invalid() }
    }

    var data: Data { Data(bytes) }

    func string(_ node: Node) -> String? {
        try? JSONSerialization.jsonObject(with: Data(bytes[node.range]), options: .fragmentsAllowed) as? String
    }

    private static func skipSpace(_ b: [UInt8], _ at: inout Int) throws {
        while at < b.count, [32, 9, 10, 13].contains(b[at]) { at += 1 }
        guard at < b.count else { throw Invalid() }
    }

    private static func skipString(_ b: [UInt8], _ at: inout Int) throws {
        guard at < b.count, b[at] == UInt8(ascii: "\"") else { throw Invalid() }
        at += 1
        while at < b.count, b[at] != UInt8(ascii: "\"") { at += b[at] == UInt8(ascii: "\\") ? 2 : 1 }
        guard at < b.count else { throw Invalid() }
        at += 1
    }

    private static func scan(_ b: [UInt8], _ at: inout Int, depth: Int) throws -> Node {
        guard depth < 100 else { throw Invalid() }
        try skipSpace(b, &at)
        let start = at
        func node(_ kind: Kind) -> Node { Node(outer: start..<at, range: start..<at, kind: kind) }
        switch b[at] {
        case UInt8(ascii: "\""):
            try skipString(b, &at)
            return node(.scalar)
        case UInt8(ascii: "{"), UInt8(ascii: "["):
            let isObject = b[at] == UInt8(ascii: "{")
            let end = UInt8(ascii: isObject ? "}" : "]")
            var members: [(key: String, node: Node)] = []
            var items: [Node] = []
            at += 1
            while true {
                try skipSpace(b, &at)
                if b[at] == UInt8(ascii: ",") { at += 1; continue }
                if b[at] == end { at += 1; break }
                guard isObject else { items.append(try scan(b, &at, depth: depth + 1)); continue }
                let keyStart = at
                try skipString(b, &at)
                guard let key = try JSONSerialization.jsonObject(with: Data(b[keyStart..<at]), options: .fragmentsAllowed) as? String,
                      !members.contains(where: { $0.key == key }) else { throw Invalid() } // takror kalit: qaysi biri amalda noma'lum
                try skipSpace(b, &at)
                guard b[at] == UInt8(ascii: ":") else { throw Invalid() }
                at += 1
                var value = try scan(b, &at, depth: depth + 1)
                value.outer = keyStart..<at
                members.append((key, value))
            }
            return node(isObject ? .object(members) : .array(items))
        default:
            while at < b.count, ![44, 93, 125, 32, 9, 10, 13].contains(b[at]) { at += 1 }
            guard at > start else { throw Invalid() }
            return node(.scalar)
        }
    }

    func children(_ node: Node) -> [Node] {
        switch node.kind {
        case .object(let members): return members.map(\.node)
        case .array(let items): return items
        case .scalar: return []
        }
    }

    func member(_ key: String, of node: Node) -> Node? {
        guard case .object(let members) = node.kind else { return nil }
        return members.first { $0.key == key }?.node
    }

    /// `start` gacha faqat bo'shliq bo'lsa, qator boshidagi bo'shliq.
    private func indent(before start: Int) -> String? {
        var at = start
        while at > 0, [32, 9].contains(bytes[at - 1]) { at -= 1 }
        return at > 0 && bytes[at - 1] == 10 ? String(decoding: bytes[at..<start], as: UTF8.self) : nil
    }

    private func lineIndent(of position: Int) -> String {
        var line = position
        while line > 0, bytes[line - 1] != 10 { line -= 1 }
        return String(decoding: bytes[line..<position].prefix { [32, 9].contains($0) }, as: UTF8.self)
    }

    private var unit: String {
        guard let first = children(root).first else { return "  " }
        return indent(before: first.outer.lowerBound).flatMap { $0.isEmpty ? nil : $0 } ?? "  "
    }

    /// Oxiriga qo'shadi. Obyekt uchun `key` beriladi.
    mutating func append(_ value: JSONValue, key: String? = nil, to node: Node) throws {
        func text(_ indent: String, _ unit: String) -> String {
            (key.map { JSONValue.string($0).render(indent: "", unit: "") + ": " } ?? "") + value.render(indent: indent, unit: unit)
        }
        if let last = children(node).last {
            let first = children(node)[0].outer.lowerBound
            let item = indent(before: first).map { ",\n" + $0 + text($0, unit) } ?? ", " + text("", "")
            try replace(last.outer.upperBound..<last.outer.upperBound, with: item)
        } else {
            let base = lineIndent(of: node.range.lowerBound)
            try replace(node.range.lowerBound + 1..<node.range.upperBound - 1,
                        with: "\n" + base + unit + text(base + unit, unit) + "\n" + base)
        }
    }

    mutating func remove(_ index: Int, from node: Node) throws {
        let all = children(node)
        if all.count == 1 {
            try replace(node.range.lowerBound + 1..<node.range.upperBound - 1, with: "")
        } else if index > 0 {
            try replace(all[index - 1].outer.upperBound..<all[index].outer.upperBound, with: "")
        } else {
            try replace(all[0].outer.lowerBound..<all[1].outer.lowerBound, with: "")
        }
    }

    private mutating func replace(_ range: Range<Int>, with text: String) throws {
        bytes.replaceSubrange(range, with: Array(text.utf8))
        self = try JSONText(data)
    }
}

/// Asbob sozlamasiga hook qo'shadi va olib tashlaydi. Faqat foydalanuvchi shu asbobni yoqsa yoki o'chirsa ishlaydi.
final class AgentSetup: ObservableObject {
    enum Problem: Error { case unreadable, foreign, failed }

    let files: AgentFiles
    @Published private(set) var detected: [AgentTool] = []
    @Published private(set) var on: Set<String> = []
    @Published private(set) var problems: [String: Problem] = [:]
    /// Hook'i kamida bir marta ishlagan asboblar. Codex yangi hook'ni foydalanuvchi tasdiqlamaguncha ishga tushirmaydi.
    @Published private(set) var heard: Set<String>
    private let defaults: UserDefaults
    private static let heardKey = "agents.heard"

    init(files: AgentFiles = .real, defaults: UserDefaults = .standard) {
        self.files = files
        self.defaults = defaults
        heard = Set(defaults.stringArray(forKey: Self.heardKey) ?? [])
    }

    /// Holat fayllarning o'zidan o'qiladi: foydalanuvchi hook'ni qo'lda o'chirgan bo'lishi mumkin.
    func refresh() {
        let active = Set(AgentTool.all.filter(isInstalled).map(\.id))
        // O'chirib tashlangan asbobning hook'i qolgan bo'lsa u ham ko'rinadi: aks holda uni olib tashlab bo'lmasdi.
        let found = AgentTool.all.filter { $0.isPresent(home: files.home) || active.contains($0.id) }
        if found.map(\.id) != detected.map(\.id) { detected = found }
        if active != on { on = active }
    }

    func set(_ tool: AgentTool, on enable: Bool) {
        do {
            if enable {
                try files.prepare() // sozlama hech qachon yo'q skriptga ishora qilmasin
                mark(tool, heard: false)
            }
            try apply(tool, on: enable)
            problems[tool.id] = nil
        } catch {
            problems[tool.id] = error as? Problem ?? .failed
        }
        refresh()
    }

    /// Oxirgi qadam foydalanuvchida: Codex yangi hook'ni o'zi tasdiqlatadi, NowBar buni aylanib o'tmaydi.
    func needsTrust(_ tool: AgentTool) -> Bool {
        tool.id == AgentTool.codex.id && on.contains(tool.id) && !heard.contains(tool.id)
    }

    func mark(_ tool: AgentTool, heard isHeard: Bool) {
        guard heard.contains(tool.id) != isHeard else { return }
        if isHeard { heard.insert(tool.id) } else { heard.remove(tool.id) }
        defaults.set(heard.sorted(), forKey: Self.heardKey)
    }

    func showDemo() {
        detected = AgentTool.all
        on = ["claude", "codex"]
        heard = ["claude"]
    }

    private func file(_ path: String) -> URL {
        // Sozlamalari dotfiles repo'siga havola (symlink) bo'lganlar ko'p: havolaning o'zi buzilmasin.
        files.home.appendingPathComponent(path).resolvingSymlinksInPath()
    }

    private func isInstalled(_ tool: AgentTool) -> Bool {
        switch tool.config {
        case .plugin(let path, _): return (try? String(contentsOf: file(path), encoding: .utf8))?.hasPrefix(AgentFiles.pluginMark) == true
        case .nested(let path, _, _), .flat(let path, _), .named(let path, _):
            guard let data = try? Data(contentsOf: file(path)), let text = try? JSONText(data) else { return false }
            return ours(in: text, under: key(tool)) != nil
        }
    }

    /// Hodisalar turadigan joy.
    private func key(_ tool: AgentTool) -> String {
        if case .named = tool.config { return "nowbar" }
        return "hooks"
    }

    private func apply(_ tool: AgentTool, on: Bool) throws {
        switch tool.config {
        case .plugin(let path, let text):
            let url = file(path)
            let old = try? Data(contentsOf: url)
            if let old, !old.starts(with: Data(AgentFiles.pluginMark.utf8)) { throw Problem.foreign }
            if on {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try write(Data(text(files.socket.path).utf8), to: url, old: old)
            } else if old != nil {
                try FileManager.default.removeItem(at: url)
            }
        case .nested(let path, let units, let hooks):
            try edit(tool, file(path), on: on, isFlat: false, entries: hooks.filter { isSupported($0, by: tool) }.map { hook in
                var command: [(String, JSONValue)] = [
                    ("type", .string("command")),
                    ("command", .string(files.command(tool, asks: hook.asks))),
                    // Island so'rovni undan oldinroq o'zi qo'yib yuboradi.
                    ("timeout", .number((hook.asks ? Int(tool.hold) + 15 : hook.timeout) * units)),
                ]
                if hook.asks, tool.id == AgentTool.codex.id {
                    command.append(("statusMessage", .string("Waiting for an answer in NowBar, then asking here")))
                }
                let group: [(String, JSONValue)] = (hook.matcher.map { [("matcher", .string($0))] } ?? [])
                    + [("hooks", .array([.object(command)]))]
                return (hook.event, .object(group))
            })
        case .flat(let path, let hooks):
            try edit(tool, file(path), on: on, isFlat: true, entries: hooks.map {
                ($0.event, .object(($0.matcher.map { [("matcher", .string($0))] } ?? [])
                    + [("command", .string(files.command(tool, asks: $0.asks))), ("timeout", .number($0.timeout))]))
            })
        case .named(let path, let hooks):
            try edit(tool, file(path), on: on, isFlat: false, entries: hooks.map {
                let command = JSONValue.object([("type", .string("command")), ("command", .string(files.command(tool, asks: $0.asks))),
                                                ("timeout", .number($0.timeout))])
                return ($0.event, $0.matcher.map { .object([("matcher", .string($0)), ("hooks", .array([command]))]) } ?? command)
            })
        }
    }

    /// Notanish hodisa eski Claude Code'da ogohlantirish oynasini chiqaradi. Versiya havola yo'lidan o'qiladi
    /// (versions/2.1.358), dastur ishga tushirilmaydi. Bilib bo'lmasa bunday hook qo'yilmaydi.
    private func isSupported(_ hook: AgentTool.Hook, by tool: AgentTool) -> Bool {
        guard let since = hook.since else { return true }
        let places = [files.home.appendingPathComponent(".local/bin"), URL(fileURLWithPath: "/opt/homebrew/bin"),
                      URL(fileURLWithPath: "/usr/local/bin")]
        for place in places {
            let path = place.appendingPathComponent(tool.id).resolvingSymlinksInPath().path
            if let range = path.range(of: #"\d+\.\d+\.\d+"#, options: .regularExpression) {
                return since.compare(path[range], options: .numeric) != .orderedDescending
            }
        }
        return false
    }

    private func edit(_ tool: AgentTool, _ url: URL, on: Bool, isFlat: Bool, entries: [(String, JSONValue)]) throws {
        let old = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
        guard old != nil || on else { return }
        let source = old.map { $0.allSatisfy { [32, 9, 10, 13].contains($0) } ? Data("{}\n".utf8) : $0 } ?? Data("{}\n".utf8)
        guard var text = try? JSONText(source) else { throw Problem.unreadable }
        let key = key(tool)
        do {
            while let place = ours(in: text, under: key) { try text.remove(place.index, from: place.node) }
            if on {
                if isFlat, text.member("version", of: text.root) == nil {
                    try text.append(.number(1), key: "version", to: text.root)
                }
                for (event, entry) in entries {
                    if text.member(key, of: text.root) == nil {
                        try text.append(.object([(event, .array([entry]))]), key: key, to: text.root)
                        continue
                    }
                    guard let hooks = text.member(key, of: text.root), case .object = hooks.kind else { throw Problem.unreadable }
                    guard let list = text.member(event, of: hooks) else {
                        try text.append(.array([entry]), key: event, to: hooks)
                        continue
                    }
                    guard case .array = list.kind else { throw Problem.unreadable }
                    try text.append(entry, to: list)
                }
            }
        } catch is JSONText.Invalid { throw Problem.unreadable }
        // Yozishdan oldin: o'zimiznikidan boshqa hech narsa o'zgarmaganiga ishonch hosil qilamiz.
        guard let before = try? others(source, isFlat, key), let after = try? others(text.data, isFlat, key), before == after
        else { throw Problem.failed }
        guard text.data != old else { return }
        if let old { try backUp(old, name: tool.id + "-" + url.lastPathComponent) }
        // hooks.json va nowbar.json faqat hook'lar uchun: boshqa hech narsa qolmasa bo'sh fayl qoldirmaymiz.
        if !on, ["hooks.json", "nowbar.json"].contains(url.lastPathComponent), after.count == 0 {
            return try FileManager.default.removeItem(at: url)
        }
        try write(text.data, to: url, old: old)
    }

    /// Olib tashlanadigan joy. Bizdan keyin bo'sh qoladigan guruh, hodisa va "hooks" ham ketadi.
    private func ours(in text: JSONText, under key: String) -> (node: JSONText.Node, index: Int)? {
        guard let hooks = text.member(key, of: text.root) else { return nil }
        let root = (text.root, text.children(text.root).firstIndex { $0.range == hooks.range } ?? 0)
        for (e, event) in text.children(hooks).enumerated() {
            for (g, group) in text.children(event).enumerated() {
                var chain = [(event, g), (hooks, e), root]
                if isOurs(group, text) { return climb(chain, text) }
                guard let list = text.member("hooks", of: group) else { continue }
                for (h, hook) in text.children(list).enumerated() where isOurs(hook, text) {
                    chain.insert((list, h), at: 0)
                    return climb(chain, text)
                }
            }
        }
        return nil
    }

    private func isOurs(_ node: JSONText.Node, _ text: JSONText) -> Bool {
        text.member("command", of: node).flatMap(text.string).map(files.isOurs) ?? false
    }

    private func climb(_ chain: [(JSONText.Node, Int)], _ text: JSONText) -> (node: JSONText.Node, index: Int) {
        chain.first { text.children($0.0).count > 1 } ?? chain[chain.count - 1]
    }

    /// Bizning yozuvlarsiz mazmun, bo'sh qolgan idishlarsiz.
    private func others(_ data: Data, _ isFlat: Bool, _ key: String) throws -> NSDictionary {
        var root = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        func isOurs(_ hook: Any) -> Bool { ((hook as? [String: Any])?["command"] as? String).map(files.isOurs) ?? false }
        if var hooks = root[key] as? [String: Any] {
            for (event, value) in hooks {
                guard let list = value as? [Any] else { continue }
                let rest = list.compactMap { group -> Any? in
                    if isOurs(group) { return nil }
                    guard var fields = group as? [String: Any], let inner = fields["hooks"] as? [Any],
                          inner.contains(where: isOurs) else { return group }
                    fields["hooks"] = inner.filter { !isOurs($0) }
                    return (fields["hooks"] as? [Any])?.isEmpty == true ? nil : fields
                }
                hooks[event] = rest.isEmpty ? nil : rest
            }
            root[key] = hooks.isEmpty ? nil : hooks
        }
        if isFlat, root["version"] as? Int == 1 { root["version"] = nil }
        return root as NSDictionary
    }

    /// Sozlamada maxfiy kalitlar bo'lishi mumkin: nusxa o'z yopiq papkamizda turadi, oxirgi beshtasi saqlanadi.
    private func backUp(_ data: Data, name: String) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: files.backups, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        let stamp = String(format: "%.0f", Date().timeIntervalSince1970 * 1000)
        let copy = files.backups.appendingPathComponent(stamp + "-" + name)
        guard manager.createFile(atPath: copy.path, contents: data, attributes: [.posixPermissions: 0o600])
        else { throw Problem.failed }
        let copies = try manager.contentsOfDirectory(atPath: files.backups.path).filter { $0.hasSuffix("-" + name) }.sorted()
        for extra in copies.dropLast(5) { try? manager.removeItem(at: files.backups.appendingPathComponent(extra)) }
    }

    /// Yonma-yon vaqtinchalik faylga yozib, o'rniga almashtiradi: asbob yarim yozilgan faylni o'qib qolmaydi.
    private func write(_ data: Data, to url: URL, old: Data?) throws {
        let manager = FileManager.default
        // Asbob o'rnatilgan, lekin hali ochilmagan bo'lsa sozlama papkasi ham yo'q.
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let mode = try? manager.attributesOfItem(atPath: url.path)[.posixPermissions]
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".nowbar-" + UUID().uuidString)
        guard manager.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: mode ?? 0o600])
        else { throw Problem.failed }
        // Shu orada asbobning o'zi yozib qo'ygan bo'lsa, uning o'zgarishini o'chirib yubormaymiz.
        guard (try? Data(contentsOf: url)) == old, rename(temporary.path, url.path) == 0 else {
            try? manager.removeItem(at: temporary)
            throw Problem.failed
        }
    }
}

// MARK: - Modul

/// Terminaldagi AI agentlar: kim ishlayapti, kim ruxsat kutyapti, kim tugatdi. Ruxsatga island'dan javob beriladi.
final class AgentsModule: IslandModule {
    private let center = AgentCenter()
    private let setup: AgentSetup
    private let server: AgentServer
    private let screen = AgentsScreen()
    private let limits: AgentLimits
    private var subscriptions = Set<AnyCancellable>()

    // Sarlavha, gap, so'rov matni, gap, tugmalar.
    static let gap: CGFloat = 8
    static let detail: CGFloat = 92
    static let requestHeight = Island.control + gap + detail + gap + Island.control
    /// Ro'yxatda bir vaqtda ko'rinadigan seanslar, qolgani suriladi.
    static let rows = 3
    static let rowGap: CGFloat = 6
    static func listHeight(_ count: Int, limits: Int) -> CGFloat {
        let shown = CGFloat(min(count, rows)), cards = CGFloat(limits)
        return Island.control + gap + shown * Island.homeRow + cards * AgentLimitCard.height + max(shown + cards - 1, 0) * rowGap
    }
    /// Eng baland sahifa: to'la ro'yxat va ikkala limit (Claude Code, Codex) yoki hamma asbob. Island oynasi shunga sig'adi.
    static let maxHeight = max(listHeight(rows, limits: 2), toolsHeight(AgentTool.all.count))
    /// O'chirilgan asbobning limiti ko'rsatilmaydi: u endi yangilanmaydi.
    private var shownLimits: [AgentTool] { AgentLimits.tools.filter { setup.on.contains($0.id) } }
    // Asboblar: sarlavha, izoh, gap, qatorlar.
    static let toolGap: CGFloat = 2
    static func toolsHeight(_ count: Int) -> CGFloat { Island.control + Island.settingsNote + gap + toolRows(count) }
    static func toolRows(_ count: Int) -> CGFloat {
        CGFloat(max(count, 1)) * Island.control + CGFloat(max(count, 1) - 1) * toolGap
    }

    private var limitNotice: Notice?

    init(files: AgentFiles = .real) {
        setup = AgentSetup(files: files)
        setup.refresh()
        server = AgentServer(path: files.socket.path)
        limits = AgentLimits(home: files.home)
        // Boshqa ilovalarning sozlamasiga hook qo'shadi: faqat foydalanuvchi o'zi yoqadi.
        super.init(id: "agents", symbol: "terminal.fill", defaultOn: false)
        for change in [center.objectWillChange, setup.objectWillChange, screen.objectWillChange, limits.objectWillChange] {
            change.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        }
        center.post = { [weak self] in self?.post($0) }
        center.onHeard = { [weak self] in self?.setup.mark($0, heard: true) }
        center.onEvent = { [weak self] in self?.limits.read($0) }
        // Ruxsat so'rovi ko'rinib turgan bo'lsa uni yopib qo'ymasin: javobdan keyin chiqadi.
        limits.post = { [weak self] in
            self?.limitNotice = $0
            self?.postLimit()
        }
        center.$requests.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.postLimit() }.store(in: &subscriptions)
        server.onMessage = { [weak self] in self?.center.receive($0) }
    }

    private func postLimit() {
        guard center.requests.isEmpty, let notice = limitNotice else { return }
        limitNotice = nil
        if notice.isCurrent() { post(notice) }
    }

    override var title: String { L.agents }
    override var summary: String {
        // Faqat shu Mac'da borlari aytiladi.
        let names = setup.detected.prefix(2).map(\.name).joined(separator: ", ")
        if names.isEmpty {
            return L.t("Terminaldagi AI agentlar holati. Hozircha topilmadi",
                       "Статус ИИ-агентов в терминале. Пока не найдены",
                       "Status of AI agents in the terminal. None found yet")
        }
        return L.t("\(names): holati, ruxsat so'rovi, limiti",
                   "\(names): статус, разрешения, лимиты",
                   "\(names): status, permissions, limits")
    }

    override func start() {
        setup.refresh()
        guard (try? setup.files.prepare()) != nil, server.start() else {
            return NSLog("NowBar: agents socket could not be opened")
        }
        shownLimits.forEach { limits.read($0) }
    }

    /// Hook'lar joyida qoladi: socket yo'q paytda ular jim o'tadi. Ularni foydalanuvchi asbob tugmasi bilan olib tashlaydi.
    override func stop() {
        server.stop()
        center.clear()
    }

    override var activity: Activity? {
        let waiting = center.requests.count + center.sessions.filter { $0.state == .waiting }.count
        if let request = center.requests.first {
            return Activity(level: .waiting, icon: AnyView(AgentIcon(tool: request.tool)), title: L.agentAsks(request.tool.name),
                            text: AnyView(Text(request.action + " · " + (request.folder as NSString).lastPathComponent)),
                            trailing: AnyView(EmptyView()), wing: AnyView(AgentWing(waiting: waiting)))
        }
        guard let session = center.sessions.first, session.state == .waiting || session.state == .working else { return nil }
        return Activity(level: session.state == .waiting ? .waiting : .status,
                        icon: AnyView(AgentIcon(tool: session.tool)), title: session.tool.name,
                        text: AnyView(Text(L.agentState(session) + " · " + session.project)),
                        trailing: AnyView(EmptyView()), wing: AnyView(AgentWing(waiting: waiting)))
    }

    override func showDemo() {
        center.showDemo(waiting: true)
        setup.showDemo()
        limits.showDemo()
    }

    override var pageHeight: CGFloat? {
        switch screen.shown(center, limits: shownLimits.count) {
        case .request: return Self.requestHeight
        case .sessions: return Self.listHeight(center.sessions.count, limits: shownLimits.count)
        case .tools: return Self.toolsHeight(setup.detected.count)
        }
    }

    override func page(accent: Color) -> AnyView {
        AnyView(AgentsPage(center: center, setup: setup, screen: screen, limits: limits, limited: shownLimits, accent: accent))
    }

    override var settings: AnyView? { AnyView(AgentToolList(setup: setup, accent: nil)) }
}

/// Sahifada nima ko'rinadi. So'rov doim birinchi.
final class AgentsScreen: ObservableObject {
    enum Shown { case request, sessions, tools }
    @Published var choosesTools = false

    func shown(_ center: AgentCenter, limits: Int) -> Shown {
        if !center.requests.isEmpty { return .request }
        return (center.sessions.isEmpty && limits == 0) || choosesTools ? .tools : .sessions
    }
}

// MARK: - Ko'rinishlar

struct AgentIcon: View {
    let tool: AgentTool
    var side: CGFloat = 28

    var body: some View {
        if let image = Self.image(of: tool) {
            // Tizim belgilarining chetida bo'sh joy bor: kvadratcha bilan bir xil ko'rinsin.
            Image(nsImage: image).resizable().interpolation(.high).frame(width: side * 1.22, height: side * 1.22)
                .frame(width: side, height: side)
        } else {
            Image(systemName: tool.symbol)
                .font(.system(size: side * 0.43, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: side, height: side)
                .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: side * 0.21, style: .continuous))
        }
    }

    private static var images: [String: NSImage] = [:]

    private static func image(of tool: AgentTool) -> NSImage? {
        if let image = images[tool.id] { return image }
        guard let app = tool.app else { return nil }
        // Tizim belgisi HDR bo'lishi mumkin: shundayligicha chizilsa butun island ranglari xiralashadi. Oddiy sRGB nusxasi olinadi.
        let pixels = 128
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0)?.retagging(with: .sRGB),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let size = NSSize(width: pixels, height: pixels)
        NSWorkspace.shared.icon(forFile: app.path).draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        images[tool.id] = image
        return image
    }
}

/// Yopiq island'ning o'ng qanoti. Animatsiyasiz: agent soatlab ishlasa ham CPU band bo'lmaydi.
struct AgentWing: View {
    static let alert = Color(red: 1, green: 0.62, blue: 0.25)
    let waiting: Int

    var body: some View {
        ZStack {
            if waiting > 0 {
                Circle().fill(Self.alert)
                Text(waiting > 9 ? "9+" : String(waiting))
                    .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(.black)
            } else {
                Circle().stroke(.white.opacity(0.35), lineWidth: 1.5).padding(1)
                Image(systemName: "ellipsis").font(.system(size: 9, weight: .bold)).foregroundStyle(.white.opacity(0.85))
            }
        }
        .frame(width: Island.coverSmall, height: Island.coverSmall)
    }
}

/// Balandliklari AgentsModule formulalariga 1:1 mos, eni Island'nikiga cho'ziladi.
struct AgentsPage: View {
    @ObservedObject var center: AgentCenter
    @ObservedObject var setup: AgentSetup
    @ObservedObject var screen: AgentsScreen
    @ObservedObject var limits: AgentLimits
    let limited: [AgentTool]
    var accent: Color
    @ObservedObject private var language = Language.shared

    var body: some View {
        switch screen.shown(center, limits: limited.count) {
        case .request: if let request = center.requests.first { AgentRequestView(center: center, request: request, accent: accent) }
        case .sessions: list
        case .tools: tools
        }
    }

    private func header(_ title: String, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
            Spacer(minLength: 0)
            trailing()
        }
        .frame(height: Island.control)
    }

    private var list: some View {
        VStack(spacing: 0) {
            header(L.agents) {
                // Ulanmagan asbob bo'lsa tugma nomi bilan turadi: hammasi shu sahifaning o'zida yoqiladi.
                if setup.detected.contains(where: { !setup.on.contains($0.id) }) {
                    IslandPill(title: L.agentConnect, symbol: "plus") { screen.choosesTools = true }
                } else {
                    IslandIconButton(symbol: "slider.horizontal.3", help: L.agentTools) { screen.choosesTools = true }
                }
            }
            Color.clear.frame(height: AgentsModule.gap)
            if center.sessions.count > AgentsModule.rows {
                ScrollView { rows }
            } else {
                rows
            }
            VStack(spacing: AgentsModule.rowGap) {
                ForEach(limited) { AgentLimitCard(tool: $0, limits: limits.all[$0.id] ?? [], problem: limits.problems[$0.id], needsTrust: setup.needsTrust($0), accent: accent) }
            }
            .padding(.top, center.sessions.isEmpty || limited.isEmpty ? 0 : AgentsModule.rowGap)
            .onAppear { if !Equalizer.staticMode { setup.refresh() } } // keyin o'rnatilgan asbob ham ko'rinsin
            // Sahifa ochilganda son yangi bo'lsin: Claude ilovasidagi ishlatish ham shu limitga kiradi.
            .onChange(of: limited.map(\.id), initial: true) {
                if !Equalizer.staticMode { limited.forEach { limits.read($0, maxAge: AgentLimits.pageAge) } }
            }
        }
    }

    private var rows: some View {
        VStack(spacing: AgentsModule.rowGap) { ForEach(center.sessions) { row($0) } }
    }

    private func row(_ session: AgentSession) -> some View {
        HStack(spacing: 10) {
            AgentIcon(tool: session.tool)
            VStack(alignment: .leading, spacing: 1) {
                Text(session.project.isEmpty ? session.tool.name : session.project)
                    .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                Text(session.tool.name + " · " + L.agentState(session))
                    .font(.system(size: 11))
                    .foregroundStyle(session.state == .waiting ? AgentWing.alert : .white.opacity(0.55))
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            AgentTerminalButton(pid: session.pid)
        }
        .padding(.leading, 7)
        .padding(.trailing, 4)
        .frame(height: Island.homeRow)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: Island.coverRadius, style: .continuous))
        .help(session.folder)
    }

    private var tools: some View {
        VStack(spacing: 0) {
            header(L.agentTools) {
                if !center.sessions.isEmpty || !limited.isEmpty {
                    IslandIconButton(symbol: "checkmark", help: L.agents) { screen.choosesTools = false }
                }
            }
            Text(L.agentToolsNote)
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.45))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Island.settingsNote)
            Color.clear.frame(height: AgentsModule.gap)
            AgentToolList(setup: setup, accent: accent)
        }
    }
}

/// Topilgan har bir asbob uchun bitta tugma: island sahifasida va sozlamalar oynasida bir xil.
struct AgentToolList: View {
    @ObservedObject var setup: AgentSetup
    /// nil - tizim rangi.
    var accent: Color?
    @ObservedObject private var language = Language.shared

    var body: some View {
        VStack(spacing: AgentsModule.toolGap) {
            ForEach(setup.detected) { row($0) }
            if setup.detected.isEmpty {
                Text(L.agentNoTools)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: Island.control)
            }
        }
        .onAppear { if !Equalizer.staticMode { setup.refresh() } } // namunaviy rasm haqiqiy fayllarga qaramasin
    }

    private func row(_ tool: AgentTool) -> some View {
        let isOn = setup.on.contains(tool.id)
        let problem = setup.problems[tool.id]
        return HStack(spacing: 8) {
            AgentIcon(tool: tool, side: 18)
            Text(tool.name).font(.system(size: 12)).foregroundStyle(.white.opacity(0.85)).layoutPriority(1)
            Text(problem.map(L.agentProblem) ?? (setup.needsTrust(tool) ? L.agentTrust : L.agentAbility(tool.ability)))
                .font(.system(size: 10.5))
                .foregroundStyle(problem != nil || setup.needsTrust(tool) ? AgentWing.alert : .white.opacity(0.45))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 0)
            if problem == nil, setup.needsTrust(tool) { AgentTrustButton(tool: tool) }
            Toggle("", isOn: Binding(get: { isOn }, set: { setup.set(tool, on: $0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(accent)
        }
        .frame(height: Island.control)
    }
}

/// Codex ilovasi bor bo'lsa uni ochadi, faqat terminalda bo'lsa buyruqni nusxalaydi.
struct AgentTrustButton: View {
    let tool: AgentTool

    var body: some View {
        if let app = tool.app {
            Button(L.agentOpen(tool.appName ?? tool.name)) { NSWorkspace.shared.openApplication(at: app, configuration: .init()) }
                .buttonStyle(.link).font(.system(size: 11))
        } else {
            Button(L.agentCopyHooks) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("/hooks", forType: .string)
            }
            .buttonStyle(.link).font(.system(size: 11))
        }
    }
}

/// Asbob ishlayotgan terminal oynasini oldinga chiqaradi. Oyna topilmasa ko'rinmaydi.
struct AgentTerminalButton: View {
    let pid: pid_t

    var body: some View {
        if let app = AgentProcess.app(of: pid), let url = app.bundleURL {
            IslandControl(symbol: "arrow.up.forward.app", size: 12) {
                NSWorkspace.shared.openApplication(at: url, configuration: .init())
            }
            .help(L.agentOpen(app.localizedName ?? ""))
        }
    }
}

struct AgentRequestView: View {
    /// Navbatdagi so'rov kursor ostida almashganda shuncha vaqt bosilmaydi: ko'rilmagan so'rovga ruxsat berilib ketmasin.
    private static let guardTime = Duration.milliseconds(700)

    let center: AgentCenter
    let request: AgentRequest
    var accent: Color
    @State private var ready: UUID?
    @State private var hasMore = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                AgentIcon(tool: request.tool, side: 18)
                Text(request.tool.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).layoutPriority(1)
                Text((request.folder as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).truncationMode(.head)
                    .help(request.folder)
                Spacer(minLength: 0)
                if center.requests.count > 1 {
                    Text("1/\(center.requests.count)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(AgentWing.alert)
                }
                AgentTerminalButton(pid: request.pid)
            }
            .lineLimit(1)
            .frame(height: Island.control)

            Color.clear.frame(height: AgentsModule.gap)

            detail
                .frame(maxWidth: .infinity)
                .frame(height: AgentsModule.detail)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: Island.coverRadius, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: Island.coverRadius, style: .continuous))

            Color.clear.frame(height: AgentsModule.gap)

            HStack(spacing: 6) {
                IslandPill(title: L.agentInTerminal, symbol: "terminal") { act { center.release(request.id) } }
                    .help(L.agentInTerminalHelp)
                Spacer(minLength: 0)
                IslandPill(title: L.agentDeny, symbol: "xmark") { act { center.answer(request.id, allow: false) } }
                IslandPill(title: L.agentAllow, symbol: "checkmark", highlight: accent) {
                    act { center.answer(request.id, allow: true) }
                }
            }
            .frame(height: Island.control)
        }
        .task(id: request.id) {
            try? await Task.sleep(for: Self.guardTime)
            if !Task.isCancelled { ready = request.id }
        }
    }

    private func act(_ action: () -> Void) { if ready == request.id { action() } }

    private var text: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(request.action).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white)
            Text(request.detail)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var detail: some View {
        if Equalizer.staticMode {
            text.frame(height: AgentsModule.detail, alignment: .top) // rasm chizishda ScrollView bo'sh chiqadi
        } else {
            ScrollView {
                text.background(GeometryReader { proxy in
                    Color.clear.preference(key: AgentTextEnd.self, value: proxy.frame(in: .named("agent")).maxY)
                })
            }
            .id(request.id) // yangi so'rov boshidan ko'rinadi
            .coordinateSpace(name: "agent")
            .onPreferenceChange(AgentTextEnd.self) { hasMore = $0 > AgentsModule.detail + 1 }
            .overlay(alignment: .bottomTrailing) {
                // Matn shu yerda tugamaganini yashirmaymiz.
                if hasMore {
                    Label(L.agentMore, systemImage: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(AgentWing.alert, in: Capsule())
                        .padding(6)
                        .allowsHitTesting(false)
                }
            }
        }
    }
}

private struct AgentTextEnd: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

// MARK: - Matnlar

extension L {
    static var agents: String { t("AI agentlar", "ИИ-агенты", "AI agents") }
    static var agentTools: String { t("Qaysi agentlar ko'rinsin", "Какие агенты показывать", "Agents to show") }
    static var agentToolsNote: String {
        t("Yoqilsa, shu dasturning sozlamasiga NowBar hook'i qo'shiladi",
          "При включении в настройки программы добавится хук NowBar",
          "Turning one on adds a NowBar hook to that tool's settings")
    }
    static var agentNoTools: String { t("Hech qanday agent topilmadi", "Агенты не найдены", "No agents found") }
    static func agentAbility(_ ability: AgentTool.Ability) -> String {
        switch ability {
        case .answers: return t("holat va ruxsat berish", "статус и разрешения", "status and permissions")
        case .status: return t("faqat holat", "только статус", "status only")
        case .finish: return t("faqat tugagani", "только завершение", "only when done")
        }
    }
    static var agentTrust: String {
        // Codex ChatGPT ilovasi ichida keladi: odam "Codex" degan ilovani qidirib yurmasin.
        AgentTool.codex.appName.map {
            t("oxirgi qadam: \($0) > Settings > Hooks", "последний шаг: \($0) > Settings > Hooks", "last step: \($0) > Settings > Hooks")
        } ?? t("Codex'da /hooks orqali tasdiqlang", "подтвердите в Codex через /hooks", "trust it in Codex with /hooks")
    }
    static var agentCopyHooks: String { t("/hooks nusxasi", "Копировать /hooks", "Copy /hooks") }
    static var agentConnect: String { t("Agent ulash", "Подключить", "Connect") }
    static func agentProblem(_ problem: AgentSetup.Problem) -> String {
        switch problem {
        case .unreadable: return t("sozlama fayli buzuq, tegilmadi", "файл настроек с ошибкой, не изменён", "settings file is invalid, left as is")
        case .foreign: return t("nowbar plagini boshqa fayl, tegilmadi", "плагин nowbar чужой, не изменён", "the nowbar plugin isn't ours, left as is")
        case .failed: return t("yozib bo'lmadi, o'zgarmadi", "не удалось записать, не изменён", "couldn't save, nothing changed")
        }
    }
    static func agentState(_ session: AgentSession) -> String {
        switch session.state {
        // Antigravity ko'pincha terminalda emas, o'z ilovasida ishlaydi.
        case .waiting where session.tool.id == AgentTool.antigravity.id:
            return t("javob kutyapti", "ждёт ответа", "waiting for you")
        case .waiting: return t("terminalda javob kutyapti", "ждёт ответа в терминале", "waiting in the terminal")
        case .working: return t("ishlayapti", "работает", "working")
        case .failed: return t("xato bilan to'xtadi", "остановился с ошибкой", "stopped with an error")
        case .done: return t("bo'sh", "свободен", "idle")
        }
    }
    static func agentAsks(_ name: String) -> String { t("\(name) ruxsat so'rayapti", "\(name) просит разрешение", "\(name) asks permission") }
    static func agentDone(_ name: String) -> String { t("\(name) tugatdi", "\(name): готово", "\(name) finished") }
    static func agentFailed(_ name: String) -> String { t("\(name) xato bilan to'xtadi", "\(name): ошибка", "\(name) stopped with an error") }
    static func agentOpen(_ app: String) -> String { t("\(app)'ni ochish", "Открыть \(app)", "Open \(app)") }
    static var agentAllow: String { t("Ruxsat", "Разрешить", "Allow") }
    static var agentDeny: String { t("Rad etish", "Отклонить", "Deny") }
    static var agentInTerminal: String { t("Terminalda", "В терминале", "In terminal") }
    static var agentInTerminalHelp: String {
        t("Bu yerda yopib, terminalda javob berish", "Закрыть здесь и ответить в терминале", "Close here and answer in the terminal")
    }
    static var agentMore: String { t("davomi bor", "ещё ниже", "more below") }
}
