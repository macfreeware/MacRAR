import XCTest
@testable import MacRARCore

final class FileTransferTests: XCTestCase {
    private var tmp: URL!, src: URL!, dst: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        tmp = fm.temporaryDirectory.appendingPathComponent("macrar-transfer-\(UUID().uuidString)", isDirectory: true)
        src = tmp.appendingPathComponent("kaynak", isDirectory: true)
        dst = tmp.appendingPathComponent("hedef", isDirectory: true)
        for d in [src!, dst!] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
    }

    override func tearDownWithError() throws { try? fm.removeItem(at: tmp) }

    private func file(_ name: String, in dir: URL, _ text: String = "x") throws -> URL {
        let url = dir.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testMoveNeverOverwrites() throws {
        let a = try file("a.txt", in: src, "yeni")
        _ = try file("a.txt", in: dst, "eski")
        let placed = try FileTransfer.transfer([a], to: dst, kind: .move)
        XCTAssertEqual(placed.map(\.lastPathComponent), ["a 2.txt"])
        XCTAssertEqual(try String(contentsOf: dst.appendingPathComponent("a.txt"), encoding: .utf8), "eski")
        XCTAssertEqual(try String(contentsOf: placed[0], encoding: .utf8), "yeni")
        XCTAssertFalse(fm.fileExists(atPath: a.path))
    }

    func testCopyKeepsTheSource() throws {
        let a = try file("a.txt", in: src)
        _ = try FileTransfer.transfer([a], to: dst, kind: .copy)
        XCTAssertTrue(fm.fileExists(atPath: a.path))
        XCTAssertTrue(fm.fileExists(atPath: dst.appendingPathComponent("a.txt").path))
    }

    func testMoveToSameFolderDoesNothing() throws {
        let a = try file("a.txt", in: src)
        XCTAssertEqual(try FileTransfer.transfer([a], to: src, kind: .move), [])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: src.path), ["a.txt"])
    }

    func testFolderCannotGoIntoItselfAndNothingMoves() throws {
        let a = try file("a.txt", in: src)
        let inner = dst.appendingPathComponent("ic", isDirectory: true)
        try fm.createDirectory(at: inner, withIntermediateDirectories: true)
        XCTAssertThrowsError(try FileTransfer.transfer([a, dst], to: inner, kind: .move)) {
            XCTAssertEqual($0 as? FileTransfer.Failure, .intoItself("hedef"))
        }
        XCTAssertTrue(fm.fileExists(atPath: a.path), "hata varsa hiçbir öğe taşınmamalı")
    }

    func testFreeNames() throws {
        XCTAssertEqual(FileTransfer.freeURL(for: "v1.2", isDirectory: true, in: dst).lastPathComponent, "v1.2")
        try fm.createDirectory(at: dst.appendingPathComponent("v1.2"), withIntermediateDirectories: true)
        XCTAssertEqual(FileTransfer.freeURL(for: "v1.2", isDirectory: true, in: dst).lastPathComponent, "v1.2 2")
        _ = try file("LISANS", in: dst)
        XCTAssertEqual(FileTransfer.freeURL(for: "LISANS", isDirectory: false, in: dst).lastPathComponent, "LISANS 2")
        // Kırık sembolik bağlantı da dolu sayılır.
        try fm.createSymbolicLink(atPath: dst.appendingPathComponent("b.txt").path, withDestinationPath: "/yok")
        XCTAssertEqual(FileTransfer.freeURL(for: "b.txt", isDirectory: false, in: dst).lastPathComponent, "b 2.txt")
    }

    func testKindFollowsFinder() throws {
        let a = try file("a.txt", in: src)
        XCTAssertEqual(FileTransfer.kind(for: [a], to: dst, option: false, command: false), .move)
        XCTAssertEqual(FileTransfer.kind(for: [a], to: dst, option: true, command: false), .copy)
        let app = URL(fileURLWithPath: "/Applications/Deneme.app")
        XCTAssertEqual(FileTransfer.kind(for: [app], to: dst, option: false, command: false), .copy)
        XCTAssertEqual(FileTransfer.kind(for: [app], to: dst, option: false, command: true), .move)
    }
}
