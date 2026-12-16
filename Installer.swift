import AppKit
import ServiceManagement

/// NowBar DMG'dan yoki Downloads'dan ochilsa, uni Applications'ga ko'chirishni taklif qiladi.
/// Bunday joydan ishlayotgan ilova yangilana olmaydi (Sparkle faqat o'qiladigan joyga yoza olmaydi)
/// va login item DMG'ga bog'lanib qoladi.
enum Installer {
    private static let appName = "NowBar.app"

    /// Ilova vaqtinchalik joydan ishlayaptimi.
    static let isTemporaryLocation = isTemporary(Bundle.main.bundleURL)

    static func isTemporary(_ app: URL) -> Bool {
        let path = app.path
        // Translocation: macOS karantindagi ilovani tasodifiy, faqat o'qiladigan joydan ishga tushiradi.
        if path.contains("/AppTranslocation/") { return true }
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path
        if let downloads, path.hasPrefix(downloads + "/") { return true }
        return (try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true // DMG
    }

    /// Kerak bo'lsa so'raydi. `true` qaytsa, boshqa nusxa ochilyapti va bu nusxa ishini davom ettirmasligi kerak.
    static func offerToMove() -> Bool {
        guard isTemporaryLocation else { return false }
        let target = destination()

        // Eski DMG yangi versiyani bosib ketmasin: o'rnatilgani yangiroq bo'lsa, o'shani ochamiz.
        if let installed = version(of: target), let current = version(of: Bundle.main.bundleURL),
           installed.compare(current, options: .numeric) == .orderedDescending {
            relaunch(target)
            return true
        }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L.moveTitle
        alert.informativeText = L.moveText
        alert.addButton(withTitle: L.move)
        alert.addButton(withTitle: L.notNow)
        guard alert.runModal() == .alertFirstButtonReturn else { return false }

        do {
            try install(Bundle.main.bundleURL, to: target)
        } catch {
            let failure = NSAlert(error: error)
            failure.messageText = L.moveFailed
            failure.informativeText = "\(L.moveFailedText)\n\n\(error.localizedDescription)"
            failure.runModal()
            return false
        }
        resetLoginItem()
        relaunch(target)
        return true
    }

    /// /Applications, unga yozib bo'lmasa (administrator bo'lmagan foydalanuvchi) ~/Applications.
    private static func destination() -> URL {
        let files = FileManager.default
        let shared = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let folder = files.isWritableFile(atPath: shared.path)
            ? shared : files.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        return folder.appendingPathComponent(appName)
    }

    private static func version(of app: URL) -> String? {
        // Bundle(url:) keshlaydi, shuning uchun plist to'g'ridan-to'g'ri o'qiladi.
        NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
    }

    /// Avval yoniga to'liq nusxalaydi, keyin almashtiradi: nusxalash yarmida uzilsa, eski nusxa butun qoladi.
    /// Eski nusxa o'chirilmaydi, Savatga o'tadi.
    static func install(_ source: URL, to target: URL) throws {
        let files = FileManager.default
        let folder = target.deletingLastPathComponent()
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = folder.appendingPathComponent(".NowBar-\(UUID().uuidString).app")
        do {
            try files.copyItem(at: source, to: staging)
            // Foydalanuvchi bu nusxani ochishga ruxsat berib bo'lgan. Belgi qolsa, macOS ko'chirilganini yana bloklaydi.
            clearQuarantine(staging)
            if files.fileExists(atPath: target.path) {
                quitOtherInstances()
                try files.trashItem(at: target, resultingItemURL: nil)
            }
            try files.moveItem(at: staging, to: target)
        } catch {
            try? files.removeItem(at: staging)
            throw error
        }
    }

    /// Faqat NowBar bundle'iga qo'llanadi.
    static func clearQuarantine(_ app: URL) {
        let xattr = Process()
        xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        xattr.arguments = ["-dr", "com.apple.quarantine", app.path]
        guard (try? xattr.run()) != nil else { return }
        xattr.waitUntilExit()
    }

    private static func quitOtherInstances() {
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0 != .current }
        others.forEach { $0.terminate() }
        let deadline = Date().addingTimeInterval(3)
        while others.contains(where: { !$0.isTerminated }), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }

    /// Login item vaqtinchalik joyga bog'langan bo'lishi mumkin: olib tashlaymiz, yangi nusxa o'zini qayta qo'shadi.
    /// Foydalanuvchi uni o'zi o'chirgan bo'lsa, tegmaymiz.
    private static func resetLoginItem() {
        guard SMAppService.mainApp.status == .enabled else { return }
        try? SMAppService.mainApp.unregister()
        UserDefaults.standard.removeObject(forKey: AppDelegate.loginConfiguredKey)
    }

    private static func relaunch(_ app: URL) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true // aks holda macOS shu ishlab turgan nusxani faollashtiradi
        NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}
