import AppKit
import ObjectiveC
import UniformTypeIdentifiers

/// Dosya listesinden başka uygulamalara sürükleme. SwiftUI tablosu sürükleme panosuna yalnızca dosyanın içeriğini
/// (`public.data`) koyuyor; Finder ve diğer dosya yöneticileri ise dosya yolu ya da dosya sözü bekliyor. Bu yüzden satırın
/// panoya ne yazacağı, tablonun altındaki AppKit veri kaynağında belirlenir. AppKit'e ulaşılamazsa SwiftUI'nin
/// sürüklemesi (kenar çubuğu için yeterli) geçerli kalır.
enum TableDrag {
    @MainActor private static var hooked: Set<ObjectIdentifier> = []
    /// Son sürüklemenin başladığı pencere.
    @MainActor static weak var source: AppModel?

    /// Süren sürükleme MacRAR'ın listesinden mi ve bu pencerede yok mu sayılmalı? Arşivdeki öğe pencereye bırakılamaz
    /// (kenar çubuğuna ya da Finder'a bırakılır); klasördeki dosya ise başka bir penceredeki arşive eklenebilir.
    @MainActor static func isOwnDrag(droppedOn model: AppModel, pasteboard: NSPasteboard = NSPasteboard(name: .drag)) -> Bool {
        if pasteboard.types?.contains(NSPasteboard.PasteboardType(UTType.macrarArchiveItem.identifier)) == true { return true }
        return AppModel.isOwnFolderDrag(pasteboard) && (source == nil || source === model)
    }

    /// Sürükleme fare düğmesine basmakla başlar; tablo o anda hazırlanır (SwiftUI tabloyu istediği an yenileyebilir).
    static func start() {
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { received in
            nonisolated(unsafe) let event = received   // yerel izleyici her zaman ana iş parçacığında çağrılır
            MainActor.assumeIsolated {
                guard let window = event.window, AppWindows.shared.model(for: window) != nil,
                      let frame = window.contentView?.superview else { return }
                var view = frame.hitTest(event.locationInWindow)
                while let v = view, !(v is NSTableView) { view = v.superview }
                if let table = view as? NSTableView, isFileTable(table) { prepare(table) }
            }
            return received
        }
    }

    @MainActor private static func model(for table: NSTableView) -> AppModel? {
        table.window.flatMap { AppWindows.shared.model(for: $0) }
    }

    /// Kenar çubuğu da bir tablodur ama tek sütunludur.
    @MainActor private static func isFileTable(_ table: NSTableView) -> Bool {
        model(for: table) != nil && table.numberOfColumns > 1
    }

    @MainActor private static func prepare(_ table: NSTableView) {
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        let source: AnyObject? = (table as? NSOutlineView)?.dataSource ?? table.dataSource
        guard let source, let cls = object_getClass(source), hooked.insert(ObjectIdentifier(cls)).inserted else { return }
        hook(cls, #selector(NSOutlineViewDataSource.outlineView(_:pasteboardWriterForItem:))) { table, item in
            (table as? NSOutlineView)?.row(forItem: item) ?? -1
        }
        hook(cls, #selector(NSTableViewDataSource.tableView(_:pasteboardWriterForRow:)))
    }

    private typealias ItemWriter = @convention(c) (AnyObject, Selector, NSTableView, AnyObject?) -> NSPasteboardWriting?
    private typealias RowWriter = @convention(c) (AnyObject, Selector, NSTableView, Int) -> NSPasteboardWriting?

    private static func hook(_ cls: AnyClass, _ selector: Selector, row: @escaping @MainActor (NSTableView, AnyObject?) -> Int) {
        guard let method = class_getInstanceMethod(cls, selector) else { return }
        let original = unsafeBitCast(method_getImplementation(method), to: ItemWriter.self)
        let block: @convention(block) (AnyObject, NSTableView, AnyObject?) -> NSPasteboardWriting? = { source, table, item in
            MainActor.assumeIsolated { writer(table, row: row(table, item)) } ?? original(source, selector, table, item)
        }
        class_replaceMethod(cls, selector, imp_implementationWithBlock(block), method_getTypeEncoding(method))
    }

    private static func hook(_ cls: AnyClass, _ selector: Selector) {
        guard let method = class_getInstanceMethod(cls, selector) else { return }
        let original = unsafeBitCast(method_getImplementation(method), to: RowWriter.self)
        let block: @convention(block) (AnyObject, NSTableView, Int) -> NSPasteboardWriting? = { source, table, row in
            MainActor.assumeIsolated { writer(table, row: row) } ?? original(source, selector, table, row)
        }
        class_replaceMethod(cls, selector, imp_implementationWithBlock(block), method_getTypeEncoding(method))
    }

    @MainActor private static func writer(_ table: NSTableView, row: Int) -> NSPasteboardWriting? {
        guard isFileTable(table), let model = model(for: table), table.numberOfRows == model.rows.count, model.rows.indices.contains(row) else { return nil }
        source = model
        return model.pasteboardWriter(for: model.rows[row])
    }
}

extension AppModel {
    /// Klasör listesinde dosyanın gerçek yolu, arşivde ise bırakılınca çıkarılacak bir dosya sözü.
    func pasteboardWriter(for row: Row) -> NSPasteboardWriting? {
        if isInArchive { return ArchivePromise.make(dragPayload(for: row)) }
        guard let url = row.url, let ref = try? JSONEncoder().encode(FolderItemRef(path: url.path)) else { return nil }
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        item.setData(ref, forType: NSPasteboard.PasteboardType(UTType.macrarFolderItem.identifier))
        return item
    }

    /// Süren (ya da az önce bırakılan) sürükleme MacRAR'ın kendi klasör listesinden mi?
    static func isOwnFolderDrag(_ pasteboard: NSPasteboard = NSPasteboard(name: .drag)) -> Bool {
        pasteboard.types?.contains(NSPasteboard.PasteboardType(UTType.macrarFolderItem.identifier)) == true
    }
}

/// Arşivdeki öğe için dosya sözü: bırakıldığı uygulama istediğinde çıkarılıp verilen yere konur. MacRAR içindeki bırakmalar
/// (kenar çubuğu) için öğenin arşivdeki yerini de taşır.
final class ArchivePromise: NSFilePromiseProvider, NSFilePromiseProviderDelegate {
    private static let refType = NSPasteboard.PasteboardType(UTType.macrarArchiveItem.identifier)
    private static let queue: OperationQueue = {
        let q = OperationQueue()
        q.qualityOfService = .userInitiated
        return q
    }()
    private var payload: ArchiveDragPayload?

    static func make(_ payload: ArchiveDragPayload) -> ArchivePromise {
        let promise = ArchivePromise()
        promise.payload = payload
        promise.fileType = fileType(for: payload).identifier
        promise.delegate = promise
        return promise
    }

    private static func fileType(for payload: ArchiveDragPayload) -> UTType {
        if payload.root.isDirectory { return .folder }
        let ext = (payload.root.name as NSString).pathExtension
        return ext.isEmpty ? .data : UTType(filenameExtension: ext, conformingTo: .data) ?? .data
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + [Self.refType]
    }

    override func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        type == Self.refType ? [] : super.writingOptions(forType: type, pasteboard: pasteboard)
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == Self.refType ? payload.flatMap { try? JSONEncoder().encode($0.reference) } : super.pasteboardPropertyList(forType: type)
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        payload?.root.name ?? "MacRAR"
    }

    func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { Self.queue }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
        guard let payload else { return completionHandler(CocoaError(.fileNoSuchFile)) }
        nonisolated(unsafe) let done = completionHandler
        Task.detached {
            do {
                try FileManager.default.moveItem(at: try await payload.materialize(), to: url)
                done(nil)
            } catch { done(error) }
        }
    }
}
