import AppKit
import Combine
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// Vaqtincha fayl tokchasi: notch'ga tashlangan narsalar ro'yxati. Faylning o'zi joyida qoladi, bu yerda faqat unga
/// havola (bookmark). Asl fayl hech qachon o'chirilmaydi va ko'chirilmaydi.
final class Shelf: ObservableObject {
    struct Item: Codable, Identifiable, Equatable {
        let id: UUID
        var name: String
        /// nil - asl fayli yo'q narsa (brauzerdagi rasm, matn, va'da qilingan fayl): nusxasi o'z papkamizda.
        var bookmark: Data?
    }

    /// Bu papkalardagi fayl tez yo'qoladi (masalan, skrinshot belgisidan sudralgani): havola emas, nusxa olinadi.
    static let temporaryRoots = ["/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/"]
    /// Sudrab chiqarilgan nusxa darhol o'chmaydi: qabul qilgan ilova uni keyinroq o'qishi mumkin.
    private static let copyLifetime: TimeInterval = 24 * 3600

    @Published private(set) var items: [Item] = []
    @Published private(set) var thumbnails: [UUID: NSImage] = [:]
    /// Hozirgi joylari. Sahifa ochilganda aniqlanadi: ilova ishga tushganda fayllarga tegilmaydi, aks holda macOS
    /// Desktop yoki Downloads uchun ruxsat so'rashi mumkin edi.
    @Published private(set) var urls: [UUID: URL] = [:]
    /// Topilmaganlar: o'chirilgan, savatdagi yoki ulanmagan diskdagi fayl.
    @Published private(set) var missing: Set<UUID> = []
    /// Manba ilova hali yozayotgan narsalar soni (Photos, brauzer).
    @Published private(set) var pending = 0
    /// Sudralayotgan narsa hozir island ustida.
    @Published var targeted = false

    private let root: URL
    private let temporary: [String]
    private let queue = DispatchQueue(label: "nowbar.shelf", qos: .userInitiated)
    private let promises = OperationQueue()
    private static let damaged = "shelf-damaged"
    /// Eski ro'yxatni o'qib ham, chetga olib ham bo'lmasa ustidan yozilmaydi.
    private var canSave = true
    private var list: URL { root.appendingPathComponent("shelf.json") }
    private var copies: URL { root.appendingPathComponent("Files", isDirectory: true) }

    init(root: URL = URL.applicationSupportDirectory.appendingPathComponent("NowBar/Shelf", isDirectory: true),
         temporary: [String] = Shelf.temporaryRoots) {
        self.root = root
        self.temporary = temporary
    }

    private func copyFolder(_ id: UUID) -> URL { copies.appendingPathComponent(id.uuidString, isDirectory: true) }
    private func thumbnailFile(_ id: UUID) -> URL { root.appendingPathComponent("Thumbnails/\(id.uuidString).png") }

    // MARK: Saqlash

    func load() {
        // Ro'yxat o'qilmasa nusxalarga tegilmaydi: ular foydalanuvchining yagona nusxasi bo'lishi mumkin.
        canSave = true
        do {
            items = try JSONDecoder().decode([Item].self, from: Data(contentsOf: list))
        } catch CocoaError.fileReadNoSuchFile {
            // birinchi marta
        } catch {
            let aside = root.appendingPathComponent("\(Self.damaged)-\(Int(Date().timeIntervalSince1970)).json")
            canSave = (try? FileManager.default.moveItem(at: list, to: aside)) != nil
        }
        purgeCopies()
    }

    private func save() {
        guard canSave else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONEncoder().encode(items).write(to: list, options: .atomic)
    }

    /// Ro'yxatda yo'q va muddati o'tgan nusxalarni o'chiradi.
    func purgeCopies(now: Date = Date()) {
        // Chetga olingan ro'yxat bor: ro'yxatda yo'q nusxa o'shaniki bo'lishi mumkin.
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        guard canSave, !names.contains(where: { $0.hasPrefix(Self.damaged) }) else { return }
        let folders = try? FileManager.default.contentsOfDirectory(at: copies, includingPropertiesForKeys: [.contentModificationDateKey])
        for folder in folders ?? [] where !items.contains(where: { $0.id.uuidString == folder.lastPathComponent }) {
            let changed = try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let changed, now.timeIntervalSince(changed) > Self.copyLifetime { try? FileManager.default.removeItem(at: folder) }
        }
    }

    // MARK: Qo'shish

    /// Tashlangan narsani oladi. Tartib muhim: Finder va brauzer fayl bilan birga nomi, ikonkasi va manzilini ham beradi.
    func add(from pasteboard: NSPasteboard) -> Bool {
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !files.isEmpty { return add(files) }

        let receivers = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? []
        if !receivers.isEmpty {
            receivers.forEach(receive)
            return true
        }

        if let data = pasteboard.data(forType: .png) { return addCopy(L.shelfImage + ".png") { try data.write(to: $0) } }
        if let data = pasteboard.data(forType: .tiff),
           let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) {
            return addCopy(L.shelfImage + ".png") { try png.write(to: $0) }
        }
        if let link = (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])?.first, ["http", "https"].contains(link.scheme) {
            let title = pasteboard.string(forType: NSPasteboard.PasteboardType("public.url-name")) ?? link.host() ?? ""
            return addCopy(Self.fileName(title) + ".webloc") {
                try PropertyListEncoder().encode(["URL": link.absoluteString]).write(to: $0)
            }
        }
        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            return addCopy(Self.fileName(text) + ".txt") { try Data(text.utf8).write(to: $0) }
        }
        return false
    }

    /// Matnning birinchi qatoridan fayl nomi.
    static func fileName(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        let safe = (line ?? "").map { "/:\\".contains($0) ? "-" : $0 }.prefix(40)
        // Nuqta bilan boshlangan fayl Finder'da ko'rinmaydi.
        let name = String(safe).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return name.isEmpty ? L.shelfText : name
    }

    private func add(_ files: [URL]) -> Bool {
        var added = false
        // Yangilari chapda, o'zaro tartibi saqlanadi.
        for url in files.reversed() {
            if temporary.contains(where: { url.path.hasPrefix($0) }) {
                if addCopy(url.lastPathComponent, write: { try FileManager.default.copyItem(at: url, to: $0) }) { added = true }
            } else if let old = items.first(where: { urls[$0.id]?.standardizedFileURL == url.standardizedFileURL }) {
                items.removeAll { $0.id == old.id }
                items.insert(old, at: 0)
                added = true
            } else if let bookmark = try? url.bookmarkData() {
                insert(Item(id: UUID(), name: url.lastPathComponent, bookmark: bookmark), at: url)
                added = true
            }
        }
        save()
        return added
    }

    private func addCopy(_ name: String, write: (URL) throws -> Void) -> Bool {
        let id = UUID()
        let folder = copyFolder(id)
        let file = folder.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try write(file)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return false
        }
        insert(Item(id: id, name: name, bookmark: nil), at: file)
        save()
        return true
    }

    /// Manba faylni keyinroq o'zi yozadi (Photos uni avval iCloud'dan yuklashi ham mumkin).
    private func receive(_ receiver: NSFilePromiseReceiver) {
        let inbox = copyFolder(UUID())
        guard (try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)) != nil else { return }
        pending += 1
        var left = 0
        receiver.receivePromisedFiles(atDestination: inbox, options: [:], operationQueue: promises) { [weak self] url, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if error == nil {
                    _ = self.addCopy(url.lastPathComponent) { try FileManager.default.moveItem(at: url, to: $0) }
                }
                left -= 1
                guard left == 0 else { return }
                self.pending -= 1
                // Kechikkan fayl hali shu yerda bo'lishi mumkin: faqat bo'sh papka o'chadi.
                rmdir(inbox.path)
            }
        }
        left = max(receiver.fileNames.count, 1) // nomlar chaqiruvdan keyin ma'lum bo'ladi
    }

    private func insert(_ item: Item, at url: URL) {
        items.insert(item, at: 0)
        urls[item.id] = url
        makeThumbnail(item.id, url)
    }

    // MARK: Olib tashlash

    /// Tokchadan oladi. O'z nusxamiz Chiqindi qutisiga tushadi (u yagona nusxa bo'lishi mumkin), havola qilingan asl
    /// faylga tegilmaydi.
    func remove(_ ids: Set<UUID>) {
        for item in items where ids.contains(item.id) && item.bookmark == nil {
            let folder = copyFolder(item.id)
            for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
                try? FileManager.default.trashItem(at: file, resultingItemURL: nil)
            }
            rmdir(folder.path) // qutiga tushmagan bo'lsa papka bo'sh emas va joyida qoladi
        }
        forget(ids)
    }

    /// Boshqa ilovaga sudrab chiqarilganlar tokchadan ketadi: u vaqtinchalik bekat, har safar qo'lda tozalash shart emas.
    func handedOver(_ ids: Set<UUID>) {
        for item in items where ids.contains(item.id) && item.bookmark == nil {
            // Nusxaning muddati shu paytdan sanaladi.
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: copyFolder(item.id).path)
        }
        forget(ids)
        purgeCopies()
    }

    private func forget(_ ids: Set<UUID>) {
        items.removeAll { ids.contains($0.id) }
        missing.subtract(ids)
        for id in ids {
            urls[id] = nil
            thumbnails[id] = nil
            try? FileManager.default.removeItem(at: thumbnailFile(id))
        }
        save()
    }

    // MARK: Joyi va rasmi

    /// Fayllar ko'chirilgan, nomi o'zgargan yoki o'chirilgan bo'lishi mumkin. Asosiy oqimda emas: sekin disk island'ni qotirmasin.
    func refresh(done: @escaping () -> Void = {}) {
        let items = items
        queue.async { [weak self] in
            guard let self else { return }
            let found = items.map { ($0, self.locate($0), NSImage(contentsOf: self.thumbnailFile($0.id))) }
            DispatchQueue.main.async {
                self.apply(found)
                done()
            }
        }
    }

    private func apply(_ found: [(old: Item, place: (item: Item, url: URL)?, image: NSImage?)]) {
        var changed = false
        var seen = Set<URL>()
        var repeated = Set<UUID>()
        for (old, place, image) in found {
            guard let index = items.firstIndex(where: { $0.id == old.id }) else { continue }
            guard let place else {
                urls[old.id] = nil
                missing.insert(old.id)
                if thumbnails[old.id] == nil { thumbnails[old.id] = image }
                continue
            }
            // Joylar aniqlanmasdan oldin tashlangan fayl ro'yxatda ikki marta qolishi mumkin.
            guard seen.insert(place.url.standardizedFileURL).inserted else {
                repeated.insert(old.id)
                continue
            }
            missing.remove(old.id)
            urls[old.id] = place.url
            if place.item != old {
                items[index] = place.item
                changed = true
            }
            if thumbnails[old.id] == nil {
                if let image { thumbnails[old.id] = image } else { makeThumbnail(old.id, place.url) }
            }
        }
        if !repeated.isEmpty { forget(repeated) } else if changed { save() }
    }

    private func locate(_ item: Item) -> (item: Item, url: URL)? {
        guard let bookmark = item.bookmark else {
            let url = copyFolder(item.id).appendingPathComponent(item.name)
            return (try? url.checkResourceIsReachable()) == true ? (item, url) : nil
        }
        var stale = false
        // Ulanmagan disk uchun parol oynasi chiqmasin va kutib qolinmasin.
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale),
              (try? url.checkResourceIsReachable()) == true,
              // Bookmark faylning o'zini kuzatadi, savatga tashlansa ham topadi: foydalanuvchi uchun esa u o'chirilgan.
              !url.pathComponents.contains(where: { $0 == ".Trash" || $0 == ".Trashes" }) else { return nil }
        var item = item
        item.name = url.lastPathComponent
        if stale, let fresh = try? url.bookmarkData() { item.bookmark = fresh }
        return (item, url)
    }

    /// Bir marta yasaladi va kichik PNG bo'lib saqlanadi: keyin faylning o'zi o'qilmaydi.
    private func makeThumbnail(_ id: UUID, _ url: URL) {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: ShelfModule.tile, height: ShelfModule.thumbnail),
                                                   scale: 2, representationTypes: .all)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] result, _ in
            guard let self, let image = result?.cgImage else { return }
            DispatchQueue.main.async {
                guard self.items.contains(where: { $0.id == id }) else { return }
                self.thumbnails[id] = NSImage(cgImage: image, size: .zero)
                let file = self.thumbnailFile(id)
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: file)
            }
        }
    }

    /// Dizaynni tekshirish rasmlari uchun: diskka tegmaydi.
    func showDemo() {
        let samples: [(String, UTType)] = [("Taqdimot.key", .presentation), ("IMG_2041.heic", .image),
                                           ("Shartnoma 2026.pdf", .pdf), ("Loyiha", .folder), ("demo.mov", .movie)]
        items = samples.map { Item(id: UUID(), name: $0.0, bookmark: Data()) }
        thumbnails = Dictionary(uniqueKeysWithValues: zip(items, samples).map { ($0.id, NSWorkspace.shared.icon(for: $1.1)) })
    }
}

/// Bosilgan tugma bilan fayl (yoki rasm, matn) sudralyaptimi. Oyna surish va matn belgilash sudrash buferiga hech narsa
/// yozmaydi, fayl sudrash esa boshlanishidayoq yozadi. Bu yerda faqat turlar ko'riladi, mazmun o'qilmaydi.
struct DragWatch {
    static let types = Set([.fileURL, .png, .tiff, .URL, .string]
        + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })

    private let pasteboard: NSPasteboard
    /// Tugma bosilgandagi hisob: avvalgi sudrashdan qolgan mazmun yangi harakatga tegishli emas.
    private var atPress: Int

    init(_ pasteboard: NSPasteboard = NSPasteboard(name: .drag)) {
        self.pasteboard = pasteboard
        atPress = pasteboard.changeCount
    }

    mutating func press() { atPress = pasteboard.changeCount }

    var hasContent: Bool {
        pasteboard.changeCount != atPress && !Self.types.isDisjoint(with: pasteboard.types ?? [])
    }
}

/// Tokchaga kirayotgan va undan chiqayotgan sudrashlar. Kirayotgani uchun alohida shaffof oyna bor: island yopiq paytda
/// panel sichqonchani ko'rmaydi, uni oldindan yoqib qo'yish esa ostidagi oynalarga tashlashni to'sib qo'yardi.
/// Bu oyna faqat biror narsa sudralayotganda va faqat island ustida turadi.
final class ShelfDrag: NSObject, NSDraggingSource {
    private enum Phase { case idle, incoming, outgoing(Set<UUID>) }

    private static let step: TimeInterval = 0.05
    /// Tugma qo'yib yuborilgandan keyin tashlash xabari biroz kechikib keladi.
    private static let dropDelay: TimeInterval = 0.5

    private let shelf: Shelf
    private var phase = Phase.idle
    private var watch = DragWatch()
    private var monitor: Any?
    private var timer: Timer?
    private var releasedAt: Date?
    private lazy var catcher: NSPanel = {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 4) // island panelidan bitta yuqori
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.hasShadow = false
        // Butunlay shaffof oynani window server sichqoncha uchun yo'q deb hisoblashi mumkin.
        panel.backgroundColor = .black.withAlphaComponent(0.01)
        panel.ignoresMouseEvents = false
        panel.contentView = ShelfDropView(shelf: shelf, drag: self)
        return panel
    }()

    init(_ shelf: Shelf) { self.shelf = shelf }

    var isActive: Bool { if case .idle = phase { return false } else { return true } }

    func start() {
        guard monitor == nil else { return }
        // Faqat bosish hodisasi: sichqoncha harakati paytida qo'shimcha ish yo'q.
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in self?.pressed() }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        finish()
    }

    private func pressed() {
        finish()
        watch.press()
        run()
    }

    /// Faqat tugma bosib turilganda ishlaydi. `.common`: o'zimizning sudrash paytida ham to'xtamasin.
    private func run() {
        timer?.invalidate()
        let timer = Timer(timeInterval: Self.step, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        let isPressed = NSEvent.pressedMouseButtons & 1 != 0
        switch phase {
        case .idle:
            guard isPressed else {
                timer?.invalidate()
                timer = nil
                return
            }
            guard watch.hasContent else { return }
            phase = .incoming
        case .incoming where !isPressed:
            let released = releasedAt ?? Date()
            releasedAt = released
            // Island tashqarisida qo'yib yuborilgan bo'lsa kutadigan narsa yo'q. Joyiga qaraladi, `targeted`ga emas:
            // tez tashlanganda sudrash xabari hali kelmagan bo'lishi mumkin.
            let isOver = catcher.isVisible && catcher.frame.contains(NSEvent.mouseLocation)
            if !isOver || Date().timeIntervalSince(released) > Self.dropDelay { return finish() }
        case .incoming, .outgoing: break
        }
        Modules.shared.pointer.send()
    }

    /// Island egallagan joy (ekran koordinatalarida). Bo'sh bo'lsa island yashirin: tashlash ostidagi ilovaga ketsin.
    func move(over island: NSRect) {
        guard case .incoming = phase else { return }
        guard !island.isEmpty else { return catcher.orderOut(nil) }
        if catcher.frame != island { catcher.setFrame(island, display: true) }
        if !catcher.isVisible { catcher.orderFrontRegardless() }
    }

    fileprivate func finish() {
        guard isActive else { return }
        if case .incoming = phase { catcher.orderOut(nil) }
        phase = .idle
        releasedAt = nil
        timer?.invalidate()
        timer = nil
        shelf.targeted = false
        Modules.shared.pointer.send()
    }

    // MARK: Tokchadan sudrab chiqarish

    /// Sudrash island yopilganda ham davom etadi: manba sahifa elementi emas, shu obyekt va panelning asosiy view'i.
    func begin(_ items: [(id: UUID, url: URL, image: NSImage?)], from tile: NSView, with event: NSEvent) {
        guard !isActive, !items.isEmpty, let view = tile.window?.contentView else { return }
        let frame = tile.convert(tile.bounds, to: view)
        let dragged = items.map { item in
            let dragging = NSDraggingItem(pasteboardWriter: item.url as NSURL)
            let image = item.image ?? NSWorkspace.shared.icon(forFile: item.url.path)
            let scale = min(frame.width / max(image.size.width, 1), frame.height / max(image.size.height, 1))
            let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            dragging.setDraggingFrame(NSRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                                             width: size.width, height: size.height), contents: image)
            return dragging
        }
        phase = .outgoing(Set(items.map(\.id)))
        view.beginDraggingSession(with: dragged, event: event, source: self).draggingFormation = .pile
        run()
    }

    /// Faqat nusxa: ko'chirishga ruxsat berilsa, Finder asl faylni joyidan olib ketardi.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if case .outgoing(let ids) = phase, operation != [] { shelf.handedOver(ids) }
        finish()
    }
}

/// Tashlangan narsani qabul qiladigan shaffof oyna mazmuni.
final class ShelfDropView: NSView {
    private let shelf: Shelf
    private weak var drag: ShelfDrag?

    init(shelf: Shelf, drag: ShelfDrag) {
        self.shelf = shelf
        self.drag = drag
        super.init(frame: .zero)
        registerForDraggedTypes(Array(DragWatch.types))
    }

    required init?(coder: NSCoder) { nil }

    /// Ko'chirish (.move) hech qachon qabul qilinmaydi: undan keyin manba asl faylni o'chirib yuborardi.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let allowed = sender.draggingSourceOperationMask
        guard let operation = [NSDragOperation.copy, .link, .generic].first(where: allowed.contains) else { return [] }
        shelf.targeted = true
        return operation
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        shelf.targeted = false
        Modules.shared.pointer.send()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let added = shelf.add(from: sender.draggingPasteboard)
        Modules.shared.pointer.send() // tez tashlab ketilganda island hali ochilmagan bo'lishi mumkin
        return added
    }

    override func draggingEnded(_ sender: NSDraggingInfo) { drag?.finish() }
}

/// Fayl tokchasi moduli.
final class ShelfModule: IslandModule {
    private let shelf = Shelf()
    private lazy var drag = ShelfDrag(shelf)

    // Sarlavha, gap, belgilar qatori (rasm, 4, nom). Pleyer bilan bir xil balandlikda: sahifa almashganda island sakramaydi.
    static let height = Island.expandedBody - Island.topGap - Island.bottomGap
    static let gap: CGFloat = 8
    static let label: CGFloat = 12
    static let row = height - Island.control - gap
    static let thumbnail = row - 4 - label
    /// Bir qatorga surmasdan sig'adigan belgilar: kengroq island'da kattalashmaydi, ko'proq sig'adi.
    private static let width = Island.expandedWidth - 2 * Island.pad
    static let columns = Int((width + gap) / (64 + gap))
    static let tile = (width - CGFloat(columns - 1) * gap) / CGFloat(columns)

    init() { super.init(id: "shelf", symbol: "tray.fill", defaultOn: false) }

    override var title: String { L.shelf }
    override var summary: String {
        L.t("Faylni notch'ga tashlab qo'yish va AirDrop",
            "Положить файлы к вырезу и отправить по AirDrop",
            "Drop files at the notch and send with AirDrop")
    }

    override func start() {
        shelf.load()
        drag.start()
    }

    override func stop() { drag.stop() }

    // activity yo'q: tokchada fayl turgani shoshilinch emas, yopiq island'da ekvalayzer o'rnini egallab turmasin.

    override var isDragging: Bool { drag.isActive }
    override func dragMoved(over island: NSRect) { drag.move(over: island) }

    override var pageHeight: CGFloat? { Self.height }
    override func page(accent: Color) -> AnyView { AnyView(ShelfPage(shelf: shelf, drag: drag, accent: accent)) }

    override func showDemo() { shelf.showDemo() }
}

/// Tokcha sahifasi. Balandliklar ShelfModule formulasiga 1:1 mos.
struct ShelfPage: View {
    @ObservedObject var shelf: Shelf
    let drag: ShelfDrag
    var accent: Color
    @ObservedObject private var language = Language.shared
    /// Tanlanganlar birga sudraladi; tepadagi tugmalar ham faqat ularga ta'sir qiladi. Tanlov bo'lmasa - hammasiga.
    @State private var selected: Set<UUID> = []

    var body: some View {
        ZStack {
            if shelf.items.isEmpty && shelf.pending == 0 {
                empty.transition(.opacity)
            } else {
                VStack(spacing: 0) {
                    header.frame(height: Island.control)
                    Color.clear.frame(height: ShelfModule.gap)
                    row.frame(height: ShelfModule.row)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: shelf.items)
        .animation(.easeInOut(duration: 0.15), value: shelf.targeted)
        .onAppear { if !Equalizer.staticMode { shelf.refresh() } }
        .onChange(of: shelf.items) { _, items in selected.formIntersection(items.map(\.id)) }
    }

    private var empty: some View {
        VStack(spacing: 4) {
            Image(systemName: "tray.and.arrow.down.fill")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(shelf.targeted ? accent : .white.opacity(0.6))
                .padding(.bottom, 4)
            Text(L.shelfEmpty).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
            Text(L.shelfEmptyText).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
        }
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: Island.coverRadius, style: .continuous)
                .strokeBorder(shelf.targeted ? accent : .white.opacity(0.2), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
        }
    }

    // MARK: Sarlavha

    private var targets: Set<UUID> { selected.isEmpty ? Set(shelf.items.map(\.id)) : selected }

    private var header: some View {
        HStack(spacing: 6) {
            Text(selected.isEmpty ? L.shelfCount(shelf.items.count) : L.shelfSelected(selected.count))
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)
            Spacer()
            let all = !shelf.items.isEmpty && selected.count == shelf.items.count
            IslandIconButton(symbol: all ? "checkmark.circle.fill" : "checkmark.circle", help: L.shelfSelectAll,
                             highlight: all ? accent : nil) { selected = all ? [] : Set(shelf.items.map(\.id)) }
            IslandPill(title: "AirDrop", symbol: "dot.radiowaves.up.forward") { airDrop() }
            IslandIconButton(symbol: "xmark", help: selected.isEmpty ? L.shelfClear : L.shelfClearSelected) {
                shelf.remove(targets)
            }
        }
    }

    private func airDrop() {
        let files = shelf.items.filter { targets.contains($0.id) }.compactMap { shelf.urls[$0.id] }
        guard !files.isEmpty, let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: files) else {
            return NSSound.beep()
        }
        NSApp.activate(ignoringOtherApps: true) // AirDrop oynasi boshqa oynalar ortida qolmasin
        service.perform(withItems: files)
    }

    // MARK: Belgilar

    private var row: some View {
        Group {
            if shelf.items.count + (shelf.pending > 0 ? 1 : 0) > ShelfModule.columns {
                ScrollView(.horizontal) { tiles }.scrollIndicators(.never)
            } else {
                tiles.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .overlay {
            if shelf.targeted {
                RoundedRectangle(cornerRadius: Island.coverRadius, style: .continuous)
                    .strokeBorder(accent, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .padding(-4)
            }
        }
    }

    private var tiles: some View {
        HStack(spacing: ShelfModule.gap) {
            if shelf.pending > 0 {
                ProgressView().controlSize(.small).tint(.white).frame(width: ShelfModule.tile, height: ShelfModule.row)
            }
            ForEach(shelf.items) { item in
                ShelfTile(item: item, image: shelf.thumbnails[item.id], isMissing: shelf.missing.contains(item.id),
                          isSelected: selected.contains(item.id), accent: accent,
                          onRemove: { shelf.remove([item.id]) },
                          onClick: { click(item, $0) },
                          onDrag: { drag.begin(dragged(with: item), from: $0, with: $1) })
            }
        }
    }

    private func click(_ item: Shelf.Item, _ clicks: Int) {
        guard clicks <= 2 else { return }
        // Ikki marta bosishning ikkinchisi tanlovni avvalgi holatiga qaytaradi va faylni ochadi.
        selected.formSymmetricDifference([item.id])
        if clicks == 2, let url = shelf.urls[item.id] { NSWorkspace.shared.open(url) }
    }

    /// Tanlangan belgi sudralsa hamma tanlanganlar, aks holda faqat uning o'zi.
    private func dragged(with item: Shelf.Item) -> [(id: UUID, url: URL, image: NSImage?)] {
        shelf.items.filter { selected.contains(item.id) ? selected.contains($0.id) : $0.id == item.id }
            .compactMap { item in shelf.urls[item.id].map { (item.id, $0, shelf.thumbnails[item.id]) } }
    }
}

struct ShelfTile: View {
    let item: Shelf.Item
    let image: NSImage?
    let isMissing: Bool
    let isSelected: Bool
    let accent: Color
    let onRemove: () -> Void
    let onClick: (Int) -> Void
    let onDrag: (NSView, NSEvent) -> Void
    @State private var hovering = false

    private var help: String { isMissing ? L.shelfMissing(item.name) : item.name }

    var body: some View {
        VStack(spacing: 4) {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            ZStack {
                shape.fill(.white.opacity(hovering ? 0.14 : 0.08))
                Group {
                    if let image {
                        Image(nsImage: image).resizable().scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                    } else {
                        Image(systemName: "doc.fill").font(.system(size: 20)).foregroundStyle(.white.opacity(0.4))
                    }
                }
                .padding(5)
                .opacity(isMissing ? 0.3 : 1)
                if isMissing {
                    Image(systemName: "questionmark").font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                }
            }
            .frame(width: ShelfModule.tile, height: ShelfModule.thumbnail)
            .overlay { if isSelected { shape.strokeBorder(accent, lineWidth: 2) } }
            Text(item.name)
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(isMissing ? 0.4 : 0.8))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: ShelfModule.tile, height: ShelfModule.label)
        }
        .overlay {
            // Rasmga chizishda (ImageRenderer) AppKit elementi sariq to'rtburchak bo'lib chiqadi.
            if !Equalizer.staticMode { ShelfTileMouse(help: help, onClick: onClick, onDrag: onDrag) }
        }
        .overlay(alignment: .topTrailing) {
            if hovering {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 16, height: 16)
                        .background(.black.opacity(0.75), in: Circle())
                        .padding(3)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .help(L.shelfRemove)
            }
        }
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onClick(1) }
        .accessibilityAction(named: L.shelfRemove, onRemove)
    }
}

/// Bosish va sudrash. SwiftUI'ning onDrag'i emas: u bir nechta faylni birga bermaydi va qayerga tashlanganini aytmaydi.
struct ShelfTileMouse: NSViewRepresentable {
    let help: String
    let onClick: (Int) -> Void
    let onDrag: (NSView, NSEvent) -> Void

    final class MouseView: NSView {
        private static let slop: CGFloat = 3
        var onClick: (Int) -> Void = { _ in }
        var onDrag: (NSView, NSEvent) -> Void = { _, _ in }
        /// Bosilgan hodisa: sudrash undan boshlanadi, aks holda rasm kursordan siljib qoladi.
        private var down: NSEvent?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { down = event }

        override func mouseDragged(with event: NSEvent) {
            guard let start = down, hypot(event.locationInWindow.x - start.locationInWindow.x,
                                          event.locationInWindow.y - start.locationInWindow.y) > Self.slop else { return }
            down = nil
            onDrag(self, start)
        }

        override func mouseUp(with event: NSEvent) {
            guard down != nil else { return }
            down = nil
            onClick(event.clickCount)
        }
    }

    func makeNSView(context: Context) -> MouseView { MouseView() }

    func updateNSView(_ view: MouseView, context: Context) {
        view.onClick = onClick
        view.onDrag = onDrag
        view.toolTip = help
    }
}

extension L {
    static var shelf: String { t("Tokcha", "Полка", "Shelf") }
    static var shelfEmpty: String { t("Fayllarni shu yerga tashlang", "Перетащите файлы сюда", "Drop files here") }
    static var shelfEmptyText: String {
        t("Keyin istalgan joyga sudrab oling yoki AirDrop qiling", "Потом вытащите куда угодно или отправьте по AirDrop",
          "Then drag them out anywhere or send with AirDrop")
    }
    static func shelfCount(_ n: Int) -> String { t("\(n) ta fayl", "Файлов: \(n)", n == 1 ? "1 file" : "\(n) files") }
    static func shelfSelected(_ n: Int) -> String { t("\(n) ta tanlandi", "Выбрано: \(n)", "\(n) selected") }
    static var shelfSelectAll: String { t("Hammasini tanlash", "Выбрать все", "Select all") }
    static var shelfClear: String {
        t("Tokchani tozalash (asl fayllar joyida qoladi, nusxalar Chiqindi qutisiga tushadi)",
          "Очистить полку (сами файлы останутся на месте, копии попадут в Корзину)",
          "Clear the shelf (original files stay where they are, copies go to the Trash)")
    }
    static var shelfClearSelected: String {
        t("Tanlanganlarni tokchadan olish", "Убрать выбранные с полки", "Take the selected files off the shelf")
    }
    static var shelfRemove: String { t("Tokchadan olish", "Убрать с полки", "Take off the shelf") }
    static func shelfMissing(_ name: String) -> String {
        t("\(name) topilmadi: o'chirilgan yoki diski ulanmagan", "\(name) не найден: удалён или диск не подключён",
          "\(name) was not found: it was deleted or its disk is not connected")
    }
    static var shelfImage: String { t("Rasm", "Изображение", "Image") }
    static var shelfText: String { t("Matn", "Текст", "Text") }
}
