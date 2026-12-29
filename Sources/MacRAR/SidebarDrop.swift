import SwiftUI
import UniformTypeIdentifiers
import MacRARCore

/// Kenar çubuğundaki yerlere bırakma: arşivden sürüklenenler oraya çıkarılır, diskteki dosyalar taşınır ya da kopyalanır.
/// Uygulamalar'a bırakılan arşivdeki uygulama kurulur (bkz. `ArchivedAppFlow`).
extension AppModel {
    static let placeDropTypes: [UTType] = [.macrarArchiveItem, .macrarFolderItem, .fileURL, .folder, .data]

    /// İçerik eşzamansız okunur: ana iş parçacığı sürüklenen dosyanın çıkarılmasını beklerse kilitlenir.
    func handlePlaceDrop(_ providers: [NSItemProvider], to folder: URL) -> Bool {
        guard !providers.isEmpty else { return false }
        let flags = NSEvent.modifierFlags
        let refType = UTType.macrarArchiveItem.identifier

        if providers.contains(where: { $0.hasItemConformingToTypeIdentifier(refType) }) {
            let found = DropCollector<ArchiveItemRef>(count: providers.count) { refs in
                self.extractDropped(refs, to: folder)
            }
            for p in providers {
                p.loadDataRepresentation(forTypeIdentifier: refType) { data, _ in
                    found.add(data.flatMap { try? JSONDecoder().decode(ArchiveItemRef.self, from: $0) })
                }
            }
            return true
        }
        let itemType = UTType.macrarFolderItem.identifier
        if providers.contains(where: { $0.hasItemConformingToTypeIdentifier(itemType) }) {
            let found = DropCollector<URL>(count: providers.count) { urls in
                self.transferDropped(urls, to: folder, option: flags.contains(.option), command: flags.contains(.command))
            }
            for p in providers {
                p.loadDataRepresentation(forTypeIdentifier: itemType) { data, _ in
                    found.add(data.flatMap { try? JSONDecoder().decode(FolderItemRef.self, from: $0) }.map { URL(fileURLWithPath: $0.path) })
                }
            }
            return true
        }
        // Başka bir MacRAR penceresinden sürüklenende macOS yalnızca içerik türünü iletiyor; kayıt panodadır.
        let refs = Self.draggedArchiveItems(from: NSPasteboard(name: .drag))
        if !refs.isEmpty {
            extractDropped(refs, to: folder)
            return true
        }
        // Finder dosyayı içerik türüyle (örn. düz metin) sunar; asıl yolu sürükleme panosundadır.
        let urls = Self.draggedFileURLs(from: NSPasteboard(name: .drag))
        if !urls.isEmpty {
            transferDropped(urls, to: folder, option: flags.contains(.option), command: flags.contains(.command))
            return true
        }
        // Kayıt gelmediyse macOS'un verdiği dosyanın adı, açık arşivde görünen satırlarla eşlenir.
        guard isInArchive, let archive = archiveURL else { return false }
        let found = DropCollector<String>(count: providers.count) { names in
            let model = self
            guard model.archiveURL == archive else { return }
            let wanted = Set(names.map(\.precomposedStringWithCanonicalMapping))
            let refs = model.rows.filter { wanted.contains($0.name.precomposedStringWithCanonicalMapping) }
                .map { ArchiveItemRef(archivePath: archive.path, entryPath: $0.archivePath) }
            model.extractDropped(refs, to: folder)
        }
        for p in providers {
            guard let type = p.registeredTypeIdentifiers.first(where: {
                UTType($0).map { $0.conforms(to: .folder) || $0.conforms(to: .data) } ?? false
            }) else { found.add(nil); continue }
            p.loadFileRepresentation(forTypeIdentifier: type) { url, _ in found.add(url?.lastPathComponent) }
        }
        return true
    }

    static func draggedArchiveItems(from pasteboard: NSPasteboard) -> [ArchiveItemRef] {
        let type = NSPasteboard.PasteboardType(UTType.macrarArchiveItem.identifier)
        return (pasteboard.pasteboardItems ?? []).compactMap { item in
            item.data(forType: type).flatMap { try? JSONDecoder().decode(ArchiveItemRef.self, from: $0) }
        }
    }

    static func draggedFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let found = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return found.map { ($0 as NSURL).filePathURL ?? $0 }.filter { $0.isFileURL && !$0.path.isEmpty }
    }

    func extractDropped(_ refs: [ArchiveItemRef], to folder: URL) {
        // Başka bir pencerede açık arşivden sürüklenmiş olabilir: çıkarma, arşivin açık olduğu pencerede yürür.
        let owner = refs.first.flatMap { AppWindows.shared.model(showing: URL(fileURLWithPath: $0.archivePath)) } ?? self
        Task { await owner.extractItems(refs, to: folder) }
    }

    func transferDropped(_ urls: [URL], to folder: URL, option: Bool, command: Bool) {
        Task { await transferItems(urls, to: folder, option: option, command: command) }
    }

    /// Yalnızca bırakılan öğeler çıkarılır ve arşivdeki üst klasörleri olmadan `folder` içine konur.
    func extractItems(_ refs: [ArchiveItemRef], to folder: URL) async {
        guard operation == nil, let archive = archiveURL, let listing,
              !refs.isEmpty, refs.allSatisfy({ $0.archivePath == archive.path }) else { return }
        let paths = refs.map(\.entryPath)
        // Klasörle birlikte içindeki bir öğe de seçiliyse (arama sonuçları) klasör yeter.
        let roots = paths.filter { p in !p.isEmpty && !paths.contains { p != $0 && p.hasPrefix($0 + "/") } }.map { path in
            listing.entries.first { $0.path == path } ?? ArchiveEntry(path: path, isDirectory: true, size: 0)
        }
        guard !roots.isEmpty else { return }
        let svc = service, engine = listing.engine
        let selection = ArchiveSelection.expand(roots, in: listing.entries)
        let work = ArchiveService.temporaryRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let options = ExtractOptions(destination: work, overwrite: .overwrite, keepPaths: true)
        let result: (report: OperationReport, placed: [URL])? = await performWithPassword(
            archive: archive,
            title: String(localized: "Çıkarılıyor: \(archive.lastPathComponent)"),
            initialPassword: archivePassword,
            makeTracker: {
                ProgressTracker.forExtraction(entries: selection, destination: work, flatten: false,
                                              engine: engine, style: svc.progressStyle(for: engine))
            },
            warnings: { $0.report.warnings },
            work: { password, tracker in
                let report = try await svc.extract(archive: archive, selection: selection, options: options,
                                                   password: password, tracker: tracker)
                let items = roots.map { work.appendingPathComponent($0.path) }
                    .filter { (try? FileManager.default.attributesOfItem(atPath: $0.path)) != nil }
                for item in items { AppInstaller.applyQuarantine(from: archive, to: item) }
                return (report, try FileTransfer.transfer(items, to: folder, kind: .move))
            })
        guard let result, !result.placed.isEmpty else { return }
        showNotice(result.placed.count == 1
                   ? String(localized: "“\(result.placed[0].lastPathComponent)” → \(Self.title(of: folder)): çıkarıldı")
                   : String(localized: "\(result.placed.count) öğe → \(Self.title(of: folder)): çıkarıldı"))
    }

    func transferItems(_ urls: [URL], to folder: URL, option: Bool, command: Bool) async {
        guard operation == nil, !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return }
        let kind = FileTransfer.kind(for: urls, to: folder, option: option, command: command)
        let title = kind == .move ? String(localized: "Taşınıyor: \(Self.title(of: folder))")
                                  : String(localized: "Kopyalanıyor: \(Self.title(of: folder))")
        let result = await perform(title, tracker: ProgressTracker(), delayed: true) {
            try await Task.detached { try FileTransfer.transfer(urls, to: folder, kind: kind) }.value
        }
        for model in AppWindows.shared.models where !model.isInArchive { model.reloadFolder() }   // kaynak başka pencere olabilir
        guard case .success(let placed) = result, let first = placed.first else { return }
        switch (kind, placed.count) {
        case (.move, 1): showNotice(String(localized: "“\(first.lastPathComponent)” → \(Self.title(of: folder)): taşındı"))
        case (.move, let n): showNotice(String(localized: "\(n) öğe → \(Self.title(of: folder)): taşındı"))
        case (.copy, 1): showNotice(String(localized: "“\(first.lastPathComponent)” → \(Self.title(of: folder)): kopyalandı"))
        case (.copy, let n): showNotice(String(localized: "\(n) öğe → \(Self.title(of: folder)): kopyalandı"))
        }
    }

    /// Klasörün Finder'daki adı ("Downloads" değil "İndirilenler").
    private static func title(of folder: URL) -> String { FileManager.default.displayName(atPath: folder.path) }
}

/// Birden çok sağlayıcının eşzamansız sonuçlarını toplar; hepsi gelince bir kez ana iş parçacığında bildirir.
private final class DropCollector<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var left: Int
    private var items: [T] = []
    private let done: @MainActor @Sendable ([T]) -> Void

    init(count: Int, done: @escaping @MainActor @Sendable ([T]) -> Void) {
        left = count
        self.done = done
    }

    func add(_ item: T?) {
        let ready: [T]? = lock.withLock {
            if let item { items.append(item) }
            left -= 1
            return left == 0 ? items : nil
        }
        guard let ready else { return }
        Task { @MainActor [done] in done(ready) }
    }
}

/// Klasör listesinden sürüklenen satırın yolu; yalnızca MacRAR içinde kullanılır.
struct FolderItemRef: Codable, Transferable, Sendable {
    let path: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .macrarFolderItem).visibility(.ownProcess)
    }
}

/// Klasör listesinden dosya sürüklemesi. Diğer uygulamalara giden pano içeriğini `TableDrag` belirler; bu, onun yedeğidir.
struct FolderFileDrag: Transferable, Sendable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .data) { item in
            SentTransferredFile(item.url, allowAccessingOriginalFile: false)
        }
        .suggestedFileName { $0.url.lastPathComponent }
        ProxyRepresentation { (item: FolderFileDrag) in FolderItemRef(path: item.url.path) }.visibility(.ownProcess)
    }
}

/// Aynısı klasörler için (içerik türü öğeye göre değişemediğinden ayrı tür).
struct FolderFolderDrag: Transferable, Sendable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .folder) { item in
            SentTransferredFile(item.url, allowAccessingOriginalFile: false)
        }
        .suggestedFileName { $0.url.lastPathComponent }
        ProxyRepresentation { (item: FolderFolderDrag) in FolderItemRef(path: item.url.path) }.visibility(.ownProcess)
    }
}

/// Kenar çubuğundaki bir yer ya da aygıt; üzerine sürüklenince vurgulanır.
struct PlaceRow: View {
    let place: Place
    let model: AppModel
    @State private var targeted = false

    var body: some View {
        Label(place.title, systemImage: place.icon)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(targeted ? 0.3 : 0)))
            .onDrop(of: AppModel.placeDropTypes, isTargeted: $targeted) { providers in
                model.handlePlaceDrop(providers, to: place.url)
            }
    }
}
