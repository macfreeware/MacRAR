import XCTest
import AppKit
import UniformTypeIdentifiers
import MacRARCore
@testable import MacRAR

/// Çoklu pencere: her pencerenin modeli ayrıdır ve açılan arşiv açık olanın yerine geçmez. Gerçek pencere açılmaz.
@MainActor
final class AppWindowsTests: XCTestCase {
    var tmp: URL!, one: URL!, two: URL!
    var first: AppModel { .shared }
    var windows: AppWindows { .shared }
    let fm = FileManager.default

    override func setUp() async throws {
        var tools = TestTools.paths()
        try XCTSkipUnless(tools.bsdtar != nil, "bsdtar yok")
        tools.rar = nil
        tools.unrar = nil
        first.tools = tools
        tmp = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("macrar-win-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        one = try makeZip("bir")
        two = try makeZip("iki")
        SheetPanel.isEnabled = false
        first.hasVisibleWindow = { false }
        reset()
        first.openFolder(tmp)
    }

    override func tearDown() async throws {
        reset()
        try? fm.removeItem(at: tmp)
    }

    private func reset() {
        for extra in windows.extras { windows.closed(extra.model) }
        first.closeArchive()
        first.sheet = nil
        first.alert = nil
        first.operation = nil
        first.history = NavigationHistory()
    }

    private func makeZip(_ name: String) throws -> URL {
        let file = tmp.appendingPathComponent("\(name).txt")
        try name.write(to: file, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        p.currentDirectoryURL = tmp
        p.arguments = ["-q", "\(name).zip", file.lastPathComponent]
        try p.run(); p.waitUntilExit()
        return tmp.appendingPathComponent("\(name).zip")
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(condition(), what)
    }

    func testSecondArchiveOpensInItsOwnWindow() async throws {
        windows.open(one)
        windows.open(two)   // ilki henüz yüklenirken: Finder'da iki arşiv birlikte açıldı
        XCTAssertEqual(windows.extras.count, 1)
        let second = try XCTUnwrap(windows.extras.first?.model)
        try await waitUntil("ikisi de açık") { self.first.isInArchive && second.isInArchive }
        XCTAssertEqual(first.archiveURL?.lastPathComponent, "bir.zip")
        XCTAssertEqual(second.archiveURL?.lastPathComponent, "iki.zip")
        XCTAssertEqual(first.rows.map(\.name), ["bir.txt"])
        XCTAssertEqual(second.rows.map(\.name), ["iki.txt"])

        // Durumlar ayrı: birini kapatmak ve seçmek diğerini etkilemez.
        first.selectAll()
        XCTAssertTrue(second.selection.isEmpty)
        first.closeArchive()
        XCTAssertTrue(second.isInArchive)
        XCTAssertTrue(second.canGoBack)
    }

    func testOpenArchiveIsNotOpenedTwice() async throws {
        windows.open(one)
        windows.open(one)
        XCTAssertTrue(windows.extras.isEmpty)
        try await waitUntil("açıldı") { self.first.isInArchive && !self.first.isLoading }
        windows.open(one)
        windows.openInNewWindow(one)
        XCTAssertTrue(windows.extras.isEmpty)
        try await Task.sleep(for: .milliseconds(200))
    }

    func testFolderWindowIsReusedAndBusyWindowIsNot() async throws {
        windows.open(one)
        try await waitUntil("aynı pencerede") { self.first.isInArchive }
        XCTAssertTrue(windows.extras.isEmpty)
        let folderWindow = windows.newWindow()
        XCTAssertEqual(folderWindow.folderURL.path, first.folderURL.path)
        XCTAssertFalse(folderWindow.isInArchive)
        windows.open(two)
        try await waitUntil("boştaki pencerede") { folderWindow.isInArchive }
        XCTAssertEqual(windows.extras.count, 1)

        first.closeArchive()
        first.operation = OperationState(title: "iş")
        folderWindow.closeArchive()
        folderWindow.sheet = .extract(ExtractRequest(archives: [one], selectedRows: [], defaultDestination: tmp))
        XCTAssertNil(windows.freeModel)
        XCTAssertFalse(windows.isIdleForUpdate)
        folderWindow.sheet = nil
        XCTAssertTrue(windows.freeModel === folderWindow)
        XCTAssertFalse(windows.isIdleForUpdate, "birinci pencerede iş sürüyor")
        first.operation = nil
        XCTAssertTrue(windows.isIdleForUpdate)
    }

    func testClosingWindows() async throws {
        windows.open(one)
        windows.open(two)
        let second = try XCTUnwrap(windows.extras.first?.model)
        try await waitUntil("ikisi de açık") { self.first.isInArchive && second.isInArchive }

        windows.closed(first)
        XCTAssertTrue(windows.primaryClosed)
        XCTAssertFalse(first.isInArchive, "kapanan birinci pencere boş duruma döner")
        XCTAssertTrue(windows.active === second)

        // Birinci pencere kapalıyken Finder'dan gelen Ekle penceresi bağımsız pencerede çıkar.
        first.hasVisibleWindow = { true }
        first.sheet = .extract(ExtractRequest(archives: [one], selectedRows: [], defaultDestination: tmp))
        XCTAssertTrue(first.sheetInPanel)
        first.sheet = nil

        windows.closed(second)
        XCTAssertTrue(windows.extras.isEmpty)
        XCTAssertTrue(windows.active === first)

        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        windows.attach(window, to: first)
        XCTAssertFalse(windows.primaryClosed)
        XCTAssertTrue(windows.model(for: window) === first)
        first.mainWindow = nil
    }

    func testClosingWindowCancelsItsOperation() async throws {
        let second = windows.newWindow()
        var cancelled = false
        let op = OperationState(title: "iş")
        op.cancelAction = { cancelled = true }
        second.operation = op
        windows.closed(second)
        XCTAssertTrue(cancelled)
    }

    func testToolsAndInstallStateAreShared() {
        let second = windows.newWindow()
        XCTAssertTrue(second.vault === first.vault)
        second.rarInstallProgress = "yarı"
        XCTAssertEqual(first.rarInstallProgress, "yarı")
        XCTAssertFalse(windows.isIdleForUpdate)
        first.rarInstallProgress = nil
        XCTAssertNil(second.rarInstallProgress)
    }

    /// Bir pencerede açık arşivden sürüklenen öğe başka pencerenin kenar çubuğuna bırakılabilir.
    func testDropFromAnotherWindow() async throws {
        await first.loadArchive(one)
        let second = windows.newWindow()
        let target = tmp.appendingPathComponent("hedef", isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        second.extractDropped([ArchiveItemRef(archivePath: one.path, entryPath: "bir.txt")], to: target)
        try await waitUntil("çıkarıldı") { self.fm.fileExists(atPath: target.appendingPathComponent("bir.txt").path) }

        let pasteboard = NSPasteboard(name: NSPasteboard.Name("macrar-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally(); TableDrag.source = nil }
        let row = try XCTUnwrap(second.rows.first { $0.name == "bir.txt" })
        pasteboard.clearContents()
        pasteboard.writeObjects([try XCTUnwrap(second.pasteboardWriter(for: row))])
        TableDrag.source = second
        XCTAssertTrue(TableDrag.isOwnDrag(droppedOn: second, pasteboard: pasteboard))
        XCTAssertFalse(TableDrag.isOwnDrag(droppedOn: first, pasteboard: pasteboard), "klasördeki dosya diğer penceredeki arşive eklenebilir")
        pasteboard.clearContents()
        pasteboard.writeObjects([try XCTUnwrap(first.pasteboardWriter(for: first.rows[0]))])
        XCTAssertTrue(TableDrag.isOwnDrag(droppedOn: second, pasteboard: pasteboard))
        // Pencereler arası bırakmada kayıt panodan okunur (sağlayıcıda yalnızca içerik türü var).
        let refs = AppModel.draggedArchiveItems(from: pasteboard)
        XCTAssertEqual(refs.map(\.entryPath), ["bir.txt"])
        XCTAssertEqual(refs.map(\.archivePath), [one.path])
    }
}
