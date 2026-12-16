import AppKit
import Sparkle
import SwiftUI

/// Fonda yuklab bo'lingan yangilanish: o'rnatishdan oldin nima o'zgarganini ko'rsatadi.
/// "Keyinroq" bosilsa, Sparkle uni NowBar yopilganda o'zi o'rnatadi (buni o'chirib bo'lmaydi), shuning uchun oynada aytiladi.
final class UpdateController {
    private var item: SUAppcastItem?
    private var install: (() -> Void)?
    private var window: NSWindow?

    /// O'rnatishni kutayotgan yangilanish bormi.
    var isPending: Bool { install != nil }

    func ready(_ item: SUAppcastItem, install: @escaping () -> Void) {
        self.item = item
        self.install = install
        show(activate: false)
    }

    /// `activate: false` - foydalanuvchi so'ramagan oyna: ko'rinadi, lekin yozayotgan ilovasidan fokusni olmaydi.
    func show(activate: Bool) {
        guard let item, let install else { return }
        if window == nil {
            window = AppWindow.make(width: 460) { [weak self] in self?.window?.close() } content: { close in
                UpdateView(version: item.displayVersionString, notes: Self.notes(of: item),
                           onInstall: { close(); install() }, onLater: close)
            }
        }
        guard let window else { return }
        if activate { AppWindow.present(window) } else { window.orderFrontRegardless() }
    }

    /// Appcast'dagi oddiy matn (release.sh uni CHANGELOG.md dan oladi). HTML yoki bo'sh bo'lsa, faqat havola ko'rsatiladi.
    private static func notes(of item: SUAppcastItem) -> String? {
        guard item.itemDescriptionFormat != "html",
              let text = item.itemDescription?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.hasPrefix("- ") ? "•  " + $0.dropFirst(2) : String($0) }
            .joined(separator: "\n")
    }
}

struct UpdateView: View {
    let version: String
    let notes: String?
    let onInstall: () -> Void
    let onLater: () -> Void
    @ObservedObject private var language = Language.shared

    private var current: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    private var releasePage: URL {
        URL(string: "https://github.com/khabibkhanov/nowbar/releases/tag/v\(version)")
            ?? URL(string: "https://github.com/khabibkhanov/nowbar/releases")!
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L.updateReady(version)).font(.system(size: 20, weight: .bold))
                Text(L.currentVersion(current)).font(.system(size: 12.5)).foregroundStyle(.secondary)
            }

            ScrollView {
                Text(notes ?? L.notesOnGitHub)
                    .font(.system(size: 13))
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .frame(height: notes == nil ? 44 : 170)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.08)))

            Link(L.viewOnGitHub, destination: releasePage).font(.system(size: 12.5))

            Text(L.laterNote)
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Spacer()
                Button(L.later, action: onLater)
                    .keyboardShortcut(.cancelAction)
                Button(L.installNow, action: onInstall)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 460)
    }
}
