import AppKit
import SwiftUI

extension L {
    static var notes: String { t("Eslatmalar", "Заметки", "Notes") }
    static var newTask: String { t("Yangi vazifa", "Новая задача", "New to-do") }
    static var newNote: String { t("Yangi eslatma", "Новая заметка", "New note") }
    static var switchToNote: String { t("Eslatma yozish", "Писать заметку", "Write a note instead") }
    static var switchToTask: String { t("Vazifa yozish", "Писать задачу", "Write a to-do instead") }
    static var notesEmpty: String { t("Hozircha bo'sh", "Пока пусто", "Nothing here yet") }
    static var notesEmptyHint: String {
        t("Yuqoriga yozing va Enter bosing", "Напишите сверху и нажмите Enter", "Type above and press Enter")
    }
    static var moveToTop: String { t("Eng tepaga", "Наверх", "Move to top") }
    static var delete: String { t("O'chirish", "Удалить", "Delete") }
    static var undo: String { t("Qaytarish", "Вернуть", "Undo") }
    static var clearDone: String { t("Tozalash", "Очистить", "Clear") }
    static func doneCount(_ n: Int) -> String { t("Bajarildi: \(n)", "Готово: \(n)", "Done: \(n)") }
    static func deletedCount(_ n: Int) -> String { t("O'chirildi: \(n)", "Удалено: \(n)", "Deleted: \(n)") }
    static var notesDamaged: String {
        t("Fayl buzilgan edi, nusxasi saqlandi", "Файл был повреждён, копия сохранена", "The file was damaged, a copy is kept")
    }
    static var notesUnreadable: String {
        t("Fayl ochilmadi, yozuvlar saqlanmaydi", "Файл не открылся, записи не сохранятся", "Cannot open the file, nothing is saved")
    }
    static var notesNotSaved: String { t("Faylga saqlab bo'lmadi", "Не удалось сохранить файл", "Could not save the file") }
    static var showInFinder: String { t("Finder'da ko'rsatish", "Показать в Finder", "Show in Finder") }
}

/// Eslatma va vazifalar: bitta ro'yxat, oddiy JSON fayl, faqat shu Mac'da.
final class NotesStore: ObservableObject {
    struct Entry: Codable, Identifiable, Equatable {
        var id = UUID()
        var text: String
        /// Vazifa belgilanadi, eslatma shunchaki turadi.
        var isTask = true
        var isDone = false
    }

    enum Problem { case damaged, unreadable, notSaved }

    static let shared = NotesStore()
    private static let saveDelay: TimeInterval = 0.5
    private static let undoTime: TimeInterval = 10

    /// Yangi yozuv birinchi. Bajarilganlar o'z joyida qoladi, pastga faqat ko'rsatishda tushadi: belgi olinsa
    /// yozuv eski joyiga qaytadi.
    @Published private(set) var entries: [Entry] = []
    /// Oxirgi o'chirilganlar eski o'rni bilan: qisqa vaqt qaytarish mumkin.
    @Published private(set) var removed: [(index: Int, entry: Entry)] = []
    @Published private(set) var problem: Problem?
    /// Tugallanmagan yangi yozuv: island yopilib ketsa ham yo'qolmaydi.
    var draft = ""
    var draftIsTask = true

    private let file: URL
    /// Fayl muvaffaqiyatli o'qilgandan keyingina true: o'qilmagan fayl va namunaviy holat ustidan yozilmaydi.
    private var canSave = false
    private var pendingSave: DispatchWorkItem?
    private var forget: DispatchWorkItem?

    init(file: URL = URL.applicationSupportDirectory.appendingPathComponent("NowBar/notes.json")) { self.file = file }

    var sorted: [Entry] { entries.filter { !$0.isDone } + entries.filter(\.isDone) }
    var doneCount: Int { entries.filter(\.isDone).count }

    // MARK: Commands

    func add(_ text: String, isTask: Bool) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        entries.insert(Entry(text: text, isTask: isTask), at: 0)
        save()
    }

    /// false - bo'sh matn: yozuv eskicha qoladi (o'chirish uchun alohida tugma bor).
    @discardableResult
    func rename(_ id: UUID, to text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        if let index = index(id), entries[index].text != text {
            entries[index].text = text
            save()
        }
        return true
    }

    func toggle(_ id: UUID) {
        guard let index = index(id) else { return }
        entries[index].isDone.toggle()
        save()
    }

    func moveToTop(_ id: UUID) {
        guard let index = index(id) else { return }
        entries.insert(entries.remove(at: index), at: 0)
        save()
    }

    func remove(_ id: UUID) { remove { $0.id == id } }
    func clearDone() { remove(where: \.isDone) }

    func undo() {
        for (index, entry) in removed { entries.insert(entry, at: min(index, entries.count)) }
        removed = []
        save()
    }

    private func remove(where condition: (Entry) -> Bool) {
        let gone = entries.enumerated().filter { condition($0.element) }
        guard !gone.isEmpty else { return }
        removed = gone.map { ($0.offset, $0.element) }
        entries.removeAll(where: condition)
        save()
        forget?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.removed = [] }
        forget = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.undoTime, execute: work)
    }

    private func index(_ id: UUID) -> Int? { entries.firstIndex { $0.id == id } }

    // MARK: File

    func load() {
        problem = nil
        canSave = true
        do {
            let data = try Data(contentsOf: file)
            guard let saved = try? JSONDecoder().decode([Entry].self, from: data) else {
                try FileManager.default.moveItem(at: file, to: damagedFile())
                entries = []
                problem = .damaged
                return
            }
            entries = saved
        } catch CocoaError.fileReadNoSuchFile {
            entries = []
        } catch {
            // O'qib ham, chetga olib ham bo'lmadi: ichida yozuvlar bo'lishi mumkin, ustidan yozilmaydi.
            entries = []
            canSave = false
            problem = .unreadable
        }
    }

    /// Kutib turgan o'zgarishni hoziroq yozadi (ilova yopilyapti yoki modul o'chirildi).
    func flush() {
        guard pendingSave != nil || problem == .notSaved else { return }
        pendingSave?.cancel()
        write()
    }

    func showInFinder() {
        if problem == .damaged { problem = nil } // xabar o'qildi
        let folder = file.deletingLastPathComponent()
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder.path)
    }

    private func damagedFile() -> URL {
        file.deletingLastPathComponent().appendingPathComponent("notes-damaged-\(Int(Date().timeIntervalSince1970 * 1000)).json")
    }

    private func save() {
        guard canSave else { return }
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.write() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.saveDelay, execute: work)
    }

    private func write() {
        pendingSave = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        // Avval yoniga yoziladi, keyin o'rniga qo'yiladi: yarim yozilgan fayl qolmaydi va uni faqat egasi o'qiydi.
        let fresh = file.appendingPathExtension("tmp")
        do {
            let data = try encoder.encode(entries)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard FileManager.default.createFile(atPath: fresh.path, contents: data, attributes: [.posixPermissions: 0o600]),
                  Darwin.rename(fresh.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            if problem == .notSaved { problem = nil }
        } catch {
            problem = .notSaved // keyingi o'zgarishda yana urinib ko'riladi
        }
    }

    /// Dizaynni tekshirish rasmlari uchun: fayl o'qilmaydi va yozilmaydi.
    func showDemo() {
        entries = [Entry(text: L.t("Dizaynerga javob yozish", "Ответить дизайнеру", "Reply to the designer")),
                   Entry(text: L.t("Uchrashuv 15:30 da, 4-xona", "Встреча в 15:30, комната 4", "Meeting at 15:30, room 4"), isTask: false),
                   Entry(text: L.t("Chipta olish", "Купить билеты", "Book the tickets")),
                   Entry(text: L.t("Hisobotni yuborish", "Отправить отчёт", "Send the report"), isDone: true)]
    }
}

/// Qisqa yozuv va vazifalar sahifasi. Yopiq island'da va bosh sahifada ko'rinmaydi: ro'yxat doim bor, "faol" bo'lmaydi.
final class NotesModule: IslandModule {
    private let store = NotesStore.shared

    // Yozish qatori, gap, ro'yxat. Pastki qator (qaytarish, tozalash) kerak bo'lganda ro'yxatdan joy oladi.
    static let field: CGFloat = 30
    static let row: CGFloat = 26
    static let gap: CGFloat = 8
    static let height = field + gap + 4 * row + gap + Island.control

    init() { super.init(id: "notes", symbol: "checklist", defaultOn: false) }

    override var title: String { L.notes }
    override var summary: String {
        L.t("Tezkor yozuv va bajariladigan ishlar",
            "Быстрые заметки и дела",
            "Quick notes and to-dos")
    }
    override func start() { store.load() }
    override func stop() { store.flush() }
    override func showDemo() { store.showDemo() }

    override var pageHeight: CGFloat? { Self.height }
    override func page(accent: Color) -> AnyView { AnyView(NotesPage(store: store, accent: accent)) }
}

/// Balandliklar NotesModule formulasiga 1:1 mos.
struct NotesPage: View {
    @ObservedObject var store: NotesStore
    var accent: Color
    @ObservedObject private var language = Language.shared

    var body: some View {
        VStack(spacing: NotesModule.gap) {
            NoteField(store: store)
            if store.entries.isEmpty { empty } else { list }
            if !store.removed.isEmpty {
                footer(L.deletedCount(store.removed.count)) {
                    IslandPill(title: L.undo, symbol: "arrow.uturn.backward") { store.undo() }
                }
            } else if let problem = store.problem {
                footer(text(problem)) {
                    IslandIconButton(symbol: "folder.fill", help: L.showInFinder) { store.showInFinder() }
                }
            } else if store.doneCount > 0 {
                footer(L.doneCount(store.doneCount)) {
                    IslandPill(title: L.clearDone, symbol: "checkmark") { store.clearDone() }
                }
            }
        }
        .tint(accent) // yozish kursori va belgilangan matn
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: store.entries)
        .animation(.easeInOut(duration: 0.2), value: store.removed.count)
    }

    private var list: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(store.sorted) { NoteRow(store: store, entry: $0, accent: accent) }
                }
            }
            // Yangi yozuv tepaga tushadi: pastga surilgan ro'yxatda ko'rinmay qolmasin.
            .onChange(of: store.sorted.first?.id) { _, first in
                if let first { withAnimation { scroll.scrollTo(first) } }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var empty: some View {
        VStack(spacing: 3) {
            Text(L.notesEmpty).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
            Text(L.notesEmptyHint).font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func footer<Action: View>(_ text: String, @ViewBuilder action: () -> Action) -> some View {
        HStack {
            Text(text).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
            Spacer()
            action()
        }
        .frame(height: Island.control)
        .transition(.opacity)
    }

    private func text(_ problem: NotesStore.Problem) -> String {
        switch problem {
        case .damaged: return L.notesDamaged
        case .unreadable: return L.notesUnreadable
        case .notSaved: return L.notesNotSaved
        }
    }
}

/// Yangi yozuv maydoni. Kursor ustiga kelganda klaviaturani olmaydi, faqat bosilganda.
private struct NoteField: View {
    let store: NotesStore
    @State private var text: String
    @State private var isTask: Bool
    @FocusState private var focused: Bool

    init(store: NotesStore) {
        self.store = store
        _text = State(initialValue: store.draft)
        _isTask = State(initialValue: store.draftIsTask)
    }

    var body: some View {
        HStack(spacing: 2) {
            Button {
                isTask.toggle()
                store.draftIsTask = isTask
            } label: {
                NoteIcon(isTask: isTask).foregroundStyle(.white.opacity(0.6))
            }
            .buttonStyle(PressStyle())
            .help(isTask ? L.switchToNote : L.switchToTask)

            TextField("", text: $text, prompt: Text(isTask ? L.newTask : L.newNote).foregroundStyle(.white.opacity(0.4)))
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(.white)
                .focused($focused)
                .onSubmit {
                    store.add(text, isTask: isTask)
                    text = ""
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                // Matn maydoni qatordan past: uning ustki va ostki chetini bosish ham yozishni boshlaydi.
                .onTapGesture {
                    (NSApp.currentEvent?.window as? IslandPanel)?.makeKey()
                    focused = true
                }
        }
        .padding(.leading, 3)
        .padding(.trailing, 12)
        .frame(height: NotesModule.field)
        .background(.white.opacity(focused ? 0.14 : 0.08), in: Capsule())
        .onChange(of: text) { store.draft = text }
    }
}

private struct NoteIcon: View {
    var isTask: Bool
    var isDone = false

    var body: some View {
        Image(systemName: isTask ? (isDone ? "checkmark.circle.fill" : "circle") : "note.text")
            .font(.system(size: isTask ? 13 : 11, weight: .medium))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: NotesModule.row, height: NotesModule.row)
            .contentShape(Rectangle())
    }
}

/// Bitta yozuv. Matnning o'zi maydon: bosilgan joydan tahrir qilinadi, Enter yoki boshqa joyni bosish saqlaydi.
private struct NoteRow: View {
    let store: NotesStore
    let entry: NotesStore.Entry
    var accent: Color
    @State private var text: String
    @State private var hovering = false
    @FocusState private var focused: Bool

    init(store: NotesStore, entry: NotesStore.Entry, accent: Color) {
        self.store = store
        self.entry = entry
        self.accent = accent
        _text = State(initialValue: entry.text)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 2) {
            if entry.isTask {
                Button { store.toggle(entry.id) } label: {
                    NoteIcon(isTask: true, isDone: entry.isDone)
                        .foregroundStyle(entry.isDone ? accent.opacity(0.7) : .white.opacity(0.6))
                }
                .buttonStyle(PressStyle())
            } else {
                NoteIcon(isTask: false).foregroundStyle(.white.opacity(0.35))
            }

            TextField("", text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(.white.opacity(entry.isDone ? 0.4 : 0.9))
                .focused($focused)
                .onSubmit { focused = false }
                .padding(.vertical, 5)

            HStack(spacing: 0) {
                if !entry.isDone, store.sorted.first?.id != entry.id {
                    action("arrow.up.to.line", L.moveToTop) { store.moveToTop(entry.id) }
                }
                action("xmark", L.delete) { store.remove(entry.id) }
            }
            .frame(width: 2 * NotesModule.row, alignment: .trailing)
            .opacity(hovering ? 1 : 0)
        }
        .padding(.leading, 3)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onChange(of: entry.text) { text = entry.text }
        .onChange(of: focused) { if !focused { commit() } }
        .onDisappear(perform: commit)
    }

    private func commit() {
        if !store.rename(entry.id, to: text) { text = entry.text }
    }

    private func action(_ symbol: String, _ help: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
                .frame(width: NotesModule.row, height: NotesModule.row)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help(help)
        .accessibilityLabel(help)
    }
}
