import AppKit
import SwiftUI

/// Island sozlamalaridagi "Fikr bildirish": xabar Vercel'dagi /api/feedback orqali GitHub issue bo'ladi.
/// GitHub token ilovada yo'q - faqat serverda.
final class FeedbackController {
    static let endpoint = URL(string: "https://nowbar.renth.uz/api/feedback")!
    private let player: Player
    private var window: NSWindow?

    init(player: Player) { self.player = player }

    func show() {
        // Har ochilishda bo'sh forma va yangi texnik ma'lumot.
        window?.close()
        let window = AppWindow.make(width: 460) { [weak self] in self?.window?.close() } content: { close in
            FeedbackView(diagnostics: self.diagnostics(), onClose: close)
        }
        self.window = window
        AppWindow.present(window)
    }

    /// Xatoni topish uchun kerakli minimum. Qo'shiq nomlari yuborilmaydi.
    /// Tarjima qilinmaydi: oynada aynan yuboriladigan matn ko'rinadi va uni ishlab chiquvchi o'qiydi.
    private func diagnostics() -> [(String, String)] {
        var model = [CChar](repeating: 0, count: 64)
        var size = model.count
        sysctlbyname("hw.model", &model, &size, nil, 0)
        #if arch(arm64)
        let cpu = "Apple Silicon"
        #else
        let cpu = "Intel"
        #endif
        let notch = NSScreen.screens.contains { $0.safeAreaInsets.top > 0 }
        return [
            ("NowBar", Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"),
            ("macOS", ProcessInfo.processInfo.operatingSystemVersionString),
            ("Mac", "\(String(cString: model)), \(cpu)"),
            ("Notch", notch ? "bor" : "yo'q"),
            ("Adapter", player.adapterStatus),
            ("Pleyer", player.track.bundleID.isEmpty ? "-" : player.track.bundleID),
            ("Til", Locale.current.identifier),
        ]
    }
}

struct FeedbackView: View {
    let diagnostics: [(String, String)]
    let onClose: () -> Void

    private enum Kind: String, CaseIterable { case bug, idea, other }
    private enum SendState: Equatable { case idle, sending, sent, failed(String) }

    @ObservedObject private var language = Language.shared
    @State private var kind = Kind.bug
    @State private var message = ""
    @State private var contact = ""
    @State private var includeDiagnostics = true
    @State private var state = SendState.idle

    private var canSend: Bool {
        message.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3 && state != .sending && state != .sent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L.feedback).font(.system(size: 20, weight: .bold))
                Text(L.feedbackText)
                    .font(.system(size: 12.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Picker("", selection: $kind) {
                Text(L.bug).tag(Kind.bug)
                Text(L.idea).tag(Kind.idea)
                Text(L.other).tag(Kind.other)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            ZStack(alignment: .topLeading) {
                TextEditor(text: $message)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                if message.isEmpty {
                    Text(placeholder)
                        .font(.system(size: 13)).foregroundStyle(.tertiary)
                        .padding(.horizontal, 13).padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: 140)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.08)))

            TextField(L.contact, text: $contact)
                .textFieldStyle(.roundedBorder)

            VStack(alignment: .leading, spacing: 8) {
                Toggle(L.includeDiagnostics, isOn: $includeDiagnostics)
                    .font(.system(size: 12.5))
                if includeDiagnostics {
                    Text(diagnostics.map { "\($0.0): \($0.1)" }.joined(separator: "\n"))
                        .font(.system(size: 11).monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true) // hamma qator ko'rinsin: nima yuborilishi aniq
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }

            HStack(spacing: 10) {
                status
                Spacer()
                Button(L.cancel, action: onClose)
                    .keyboardShortcut(.cancelAction)
                Button(state == .sending ? L.sending : L.send, action: send)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSend)
            }
        }
        .padding(24)
        .frame(width: 460)
    }

    private var placeholder: String {
        switch kind {
        case .bug: return L.bugHint
        case .idea: return L.ideaHint
        case .other: return L.otherHint
        }
    }

    @ViewBuilder private var status: some View {
        switch state {
        case .sent:
            Label(L.sent, systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green).font(.system(size: 12.5, weight: .medium))
        case .failed(let error):
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange).font(.system(size: 12.5))
        default:
            EmptyView()
        }
    }

    private func send() {
        state = .sending
        var payload: [String: Any] = ["type": kind.rawValue, "message": message]
        let trimmedContact = contact.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedContact.isEmpty { payload["contact"] = trimmedContact }
        if includeDiagnostics { payload["diagnostics"] = Dictionary(diagnostics, uniquingKeysWith: { a, _ in a }) }

        var request = URLRequest(url: FeedbackController.endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        request.timeoutInterval = 20

        Task { @MainActor in
            do {
                let (_, response) = try await URLSession.shared.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 201 {
                    state = .sent
                    try? await Task.sleep(for: .seconds(1.6))
                    onClose()
                } else {
                    // Server xatoni faqat o'zbekcha yozadi, shuning uchun matn javob kodidan tanlanadi.
                    state = .failed(code == 429 ? L.tooManyMessages : L.sendFailed(code))
                }
            } catch {
                state = .failed(L.offline)
            }
        }
    }
}

/// NowBar'ning oddiy oynalari (xush kelibsiz, fikr bildirish) uchun umumiy uslub: qorong'i, sarlavhasiz.
enum AppWindow {
    static func make<V: View>(width: CGFloat, onClose: @escaping () -> Void,
                              @ViewBuilder content: (@escaping () -> Void) -> V) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 400),
                              styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true // island hover'i o'z oynalarimiz ustida ham ishlasin
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(white: 0.08, alpha: 1)
        window.contentView = NSHostingView(rootView: content(onClose))
        window.center()
        return window
    }

    /// Menu bar ilovasi: oyna boshqa ilovalar ortida qolmasligi uchun avval ilovani faollashtiramiz.
    static func present(_ window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}
