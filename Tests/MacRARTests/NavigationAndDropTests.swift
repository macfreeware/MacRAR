import XCTest
import AppKit
import UniformTypeIdentifiers
import MacRARCore
@testable import MacRAR

/// Geri/ileri geçmişi ve kenar çubuğuna bırakma: gerçek zip ve geçici klasörler, pencere açılmaz.
@MainActor
final class NavigationAndDropTests: XCTestCase {
    var tmp: URL!, dst: URL!, zip: URL!
    var model: AppModel { AppModel.shared }
    let fm = FileManager.default

    override func setUp() async throws {
        var tools = TestTools.paths()
        try XCTSkipUnless(tools.bsdtar != nil, "bsdtar yok")
        tools.rar = nil
        tools.unrar = nil
        model.tools = tools
        tmp = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("macrar-nav-\(UUID().uuidString)", isDirectory: true)
        dst = tmp.appendingPathComponent("hedef", isDirectory: true)
        let docs = tmp.appendingPathComponent("docs/ic", isDirectory: true)
        try fm.createDirectory(at: dst, withIntermediateDirectories: true)
        try fm.createDirectory(at: docs, withIntermediateDirectories: true)
        try "a".write(to: docs.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "b".write(to: docs.deletingLastPathComponent().appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        zip = tmp.appendingPathComponent("deneme.zip")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        p.currentDirectoryURL = tmp
        p.arguments = ["-qr", zip.path, "docs"]
        try p.run(); p.waitUntilExit()
        model.closeArchive()
        model.sheet = nil
        model.operation = nil
        model.alert = nil
        model.hasVisibleWindow = { false }
        SheetPanel.isEnabled = false
        model.openFolder(tmp)
        model.history = NavigationHistory()
    }

    override func tearDown() async throws {
        model.closeArchive()
        model.alert = nil
        model.operation = nil
        model.history = NavigationHistory()
        try? fm.removeItem(at: tmp)
    }

    private func ref(_ path: String) -> ArchiveItemRef { ArchiveItemRef(archivePath: zip.path, entryPath: path) }

    // MARK: Geçmiş

    func testBackAndForwardThroughFoldersAndArchive() async throws {
        model.openFolder(tmp.appendingPathComponent("docs"))
        await model.loadArchive(zip)
        model.enterArchivePath("docs")
        model.enterArchivePath("docs/ic")

        await model.go(back: true)
        XCTAssertEqual(model.location, .archive(zip.path, inside: "docs"))
        await model.go(back: true)
        XCTAssertEqual(model.location, .archive(zip.path, inside: ""))
        await model.go(back: true)
        XCTAssertEqual(model.location, .folder(tmp.path + "/docs"))
        await model.go(back: true)
        XCTAssertEqual(model.location, .folder(tmp.path))
        XCTAssertFalse(model.canGoBack)

        await model.go(back: false)
        await model.go(back: false)
        XCTAssertEqual(model.location, .archive(zip.path, inside: ""), "ileri giderken arşiv yeniden açılmalı")
        await model.go(back: false)
        await model.go(back: false)
        XCTAssertEqual(model.location, .archive(zip.path, inside: "docs/ic"))
        XCTAssertFalse(model.canGoForward)
    }

    func testNewPlaceClearsForward() async throws {
        model.openFolder(tmp.appendingPathComponent("docs"))
        await model.go(back: true)
        XCTAssertTrue(model.canGoForward)
        model.openFolder(dst)
        XCTAssertFalse(model.canGoForward)
    }

    func testReopeningSameFolderIsNotRecorded() {
        model.openFolder(tmp)
        XCTAssertFalse(model.canGoBack)
    }

    func testDeletedPlacesAreSkipped() async throws {
        let gone = tmp.appendingPathComponent("gecici", isDirectory: true)
        try fm.createDirectory(at: gone, withIntermediateDirectories: true)
        model.openFolder(gone)
        model.openFolder(dst)
        try fm.removeItem(at: gone)
        await model.go(back: true)
        XCTAssertEqual(model.location, .folder(tmp.path))
    }

    func testUnreadableArchiveKeepsHistory() async throws {
        await model.loadArchive(zip)
        model.closeArchive()
        try Data("bozuk".utf8).write(to: zip)
        let before = model.history.back
        await model.go(back: true)
        XCTAssertEqual(model.location, .folder(tmp.path))
        XCTAssertEqual(model.history.back, before)
        XCTAssertNotNil(model.alert)
    }

    func testGestureDirections() {
        XCTAssertEqual(AppModel.navigationDirection(type: .swipe, deltaX: 1, button: 0), true)
        XCTAssertEqual(AppModel.navigationDirection(type: .swipe, deltaX: -1, button: 0), false)
        XCTAssertNil(AppModel.navigationDirection(type: .swipe, deltaX: 0, button: 0))
        XCTAssertEqual(AppModel.navigationDirection(type: .otherMouseUp, deltaX: 0, button: 3), true)
        XCTAssertEqual(AppModel.navigationDirection(type: .otherMouseUp, deltaX: 0, button: 4), false)
        XCTAssertNil(AppModel.navigationDirection(type: .otherMouseUp, deltaX: 0, button: 2))
    }

    // MARK: Kenar çubuğuna bırakma

    func testArchiveItemsAreExtractedWithoutParentFolders() async throws {
        await model.loadArchive(zip)
        await model.extractItems([ref("docs/ic"), ref("docs/ic/a.txt"), ref("docs/b.txt")], to: dst)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dst.path).sorted(), ["b.txt", "ic"])
        XCTAssertTrue(fm.fileExists(atPath: dst.appendingPathComponent("ic/a.txt").path))

        await model.extractItems([ref("docs/b.txt")], to: dst)
        XCTAssertTrue(fm.fileExists(atPath: dst.appendingPathComponent("b 2.txt").path), "üzerine yazılmamalı")
        XCTAssertNil(model.alert)
    }

    func testItemsOfAnotherArchiveAreRefused() async throws {
        await model.loadArchive(zip)
        await model.extractItems([ArchiveItemRef(archivePath: "/baska.zip", entryPath: "docs/b.txt")], to: dst)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dst.path), [])
    }

    func testDroppedFilesMoveOrCopy() async throws {
        let b = tmp.appendingPathComponent("docs/b.txt")
        await model.transferItems([b], to: dst, option: true, command: false)
        XCTAssertTrue(fm.fileExists(atPath: b.path))
        await model.transferItems([b], to: dst, option: false, command: false)
        XCTAssertFalse(fm.fileExists(atPath: b.path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dst.path).sorted(), ["b 2.txt", "b.txt"])
    }

    func testProvidersFromBothKindsOfDrag() async throws {
        await model.loadArchive(zip)
        let item = NSItemProvider()
        let data = try JSONEncoder().encode(ref("docs/b.txt"))
        item.registerDataRepresentation(forTypeIdentifier: UTType.macrarArchiveItem.identifier, visibility: .ownProcess) { done in
            done(data, nil); return nil
        }
        XCTAssertTrue(model.handlePlaceDrop([item], to: dst))
        try await wait(for: dst.appendingPathComponent("b.txt"))

        model.closeArchive()
        let a = tmp.appendingPathComponent("docs/ic/a.txt")
        let own = NSItemProvider()
        let path = try JSONEncoder().encode(FolderItemRef(path: a.path))
        own.registerDataRepresentation(forTypeIdentifier: UTType.macrarFolderItem.identifier, visibility: .ownProcess) { done in
            done(path, nil); return nil
        }
        XCTAssertTrue(model.handlePlaceDrop([own], to: dst))
        try await wait(for: dst.appendingPathComponent("a.txt"))
    }

    func testFinderDragIsReadFromThePasteboard() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("macrar-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects([zip as NSURL, URL(string: "https://example.com")! as NSURL])
        XCTAssertEqual(AppModel.draggedFileURLs(from: pasteboard).map(\.path), [zip.path])
    }

    /// Finder ve diğer dosya yöneticileri dosya yolu ister; MacRAR'ın kendi türü de kenar çubuğu için durur.
    func testFolderRowDragCarriesRealFileURL() async throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("macrar-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        model.openFolder(tmp.appendingPathComponent("docs"))
        // Klasör listesi arka planda yüklenir.
        for _ in 0..<200 where model.rows.map(\.name) != ["ic", "b.txt"] { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(model.rows.map(\.name), ["ic", "b.txt"])
        let writers = try model.rows.map { try XCTUnwrap(model.pasteboardWriter(for: $0)) }
        pasteboard.clearContents()
        XCTAssertFalse(AppModel.isOwnFolderDrag(pasteboard))
        pasteboard.writeObjects(writers)
        XCTAssertEqual(AppModel.draggedFileURLs(from: pasteboard).map(\.lastPathComponent), model.rows.map(\.name))
        XCTAssertTrue(AppModel.isOwnFolderDrag(pasteboard))
    }

    /// Arşiv öğesi dosya sözü olarak sunulur; söz yerine getirilince dosya ve klasör istenen yere çıkar.
    func testArchiveRowDragIsAFilePromise() async throws {
        await model.loadArchive(zip)
        model.enterArchivePath("docs")
        for row in model.rows {
            let promise = try XCTUnwrap(model.pasteboardWriter(for: row) as? ArchivePromise)
            XCTAssertEqual(promise.filePromiseProvider(promise, fileNameForType: promise.fileType), row.name)
            XCTAssertEqual(promise.fileType == UTType.folder.identifier, row.isDirectory)
            let types = promise.writableTypes(for: NSPasteboard(name: .drag)).map(\.rawValue)
            XCTAssertTrue(types.contains(UTType.macrarArchiveItem.identifier))
            XCTAssertTrue(types.contains { $0.contains("promise") }, "\(types)")
            let target = dst.appendingPathComponent(row.name)
            let error: Error? = await withCheckedContinuation { c in
                promise.filePromiseProvider(promise, writePromiseTo: target) { c.resume(returning: $0) }
            }
            XCTAssertNil(error)
            XCTAssertTrue(fm.fileExists(atPath: target.path), row.name)
        }
    }

    private func wait(for url: URL) async throws {
        for _ in 0..<200 where !fm.fileExists(atPath: url.path) { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(fm.fileExists(atPath: url.path), url.lastPathComponent)
    }
}
