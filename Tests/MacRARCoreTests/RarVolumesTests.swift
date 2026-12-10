import XCTest
@testable import MacRARCore

final class RarVolumesTests: XCTestCase {
    private func u(_ p: String) -> URL { URL(fileURLWithPath: p) }

    func testNewStyleNamesWithAndWithoutPadding() throws {
        let v = try XCTUnwrap(RarVolumes.volume(of: u("/a/Film.part03.rar")))
        XCTAssertEqual(v.index, 3)
        XCTAssertEqual(v.baseName, "Film")
        XCTAssertEqual(v.firstURL.path, "/a/Film.part01.rar")
        XCTAssertEqual(RarVolumes.volume(of: u("/a/x.PART2.RAR"))?.firstURL.lastPathComponent, "x.PART1.RAR")
        XCTAssertEqual(RarVolumes.volume(of: u("/a/x.part1.rar"))?.index, 1)
    }

    func testOldStyleNames() throws {
        XCTAssertEqual(RarVolumes.volume(of: u("/a/yedek.rar"))?.index, 1)
        let r00 = try XCTUnwrap(RarVolumes.volume(of: u("/a/yedek.r00")))
        XCTAssertEqual(r00.index, 2)
        XCTAssertEqual(r00.firstURL.path, "/a/yedek.rar")
        XCTAssertEqual(r00.setKey, RarVolumes.volume(of: u("/a/yedek.rar"))?.setKey)
        XCTAssertNil(RarVolumes.volume(of: u("/a/not.zip")))
    }

    func testCollapseKeepsOneArchivePerSetInSelectionOrder() {
        let sel = [u("/a/z.zip"), u("/a/f.part3.rar"), u("/a/f.part1.rar"), u("/a/f.part2.rar"),
                   u("/a/y.r01"), u("/a/y.rar"), u("/b/f.part2.rar")]
        let out = RarVolumes.collapse(sel, exists: { _ in false })
        XCTAssertEqual(out.map(\.path), ["/a/z.zip", "/a/f.part1.rar", "/a/y.rar", "/b/f.part2.rar"])
    }

    func testCollapseUsesFirstVolumeOnDiskWhenNotSelected() {
        let out = RarVolumes.collapse([u("/a/f.part2.rar"), u("/a/f.part3.rar")], exists: { $0.path == "/a/f.part1.rar" })
        XCTAssertEqual(out.map(\.path), ["/a/f.part1.rar"])
        XCTAssertEqual(RarVolumes.firstVolume(of: u("/a/f.part2.rar"), exists: { _ in true }).path, "/a/f.part1.rar")
        XCTAssertEqual(RarVolumes.firstVolume(of: u("/a/f.part2.rar"), exists: { _ in false }).path, "/a/f.part2.rar")
    }

    func testFinderMenuTreatsAllPartsAsOneArchive() {
        let m = FinderIntegration.menuItems(for: [u("/a/Film.part1.rar"), u("/a/Film.part2.rar")], prefixed: false)
        XCTAssertEqual(m.last?.action, .extractFolder)
        XCTAssertEqual(m.last?.title, "“Film/” klasörüne Çıkar")
    }

    func testParserMergesSpanningEntriesFromAllVolumes() {
        let text = """
        UNRAR 7.23 freeware      Copyright (c) 1993-2026 Alexander Roshal

        Archive: d.part1.rar
        Details: RAR 5, volume 1

                Name: src/buyuk.bin
                Type: File
                Size: 3000000
         Packed size: 1048398
               Ratio: -->

        Archive: d.part2.rar
        Details: RAR 5, volume 2

                Name: src/buyuk.bin
                Type: File
                Size: 3000000
         Packed size: 1048397
               Ratio: <->

        Archive: d.part3.rar
        Details: RAR 5, volume 3

                Name: src/buyuk.bin
                Type: File
                Size: 3000000
         Packed size: 903205
               Ratio: <--
               CRC32: 460F7141

                Name: src/not.txt
                Type: File
                Size: 8
         Packed size: 8
               Ratio: 100%

        """
        let r = RarListParser.parse(text)
        XCTAssertEqual(r.entries.map(\.path), ["src/buyuk.bin", "src/not.txt"])
        XCTAssertEqual(r.entries[0].packedSize, 1048398 + 1048397 + 903205)
        XCTAssertEqual(r.entries[0].crc32, "460F7141")
        XCTAssertEqual(r.info.flags, ["volume 1"])
        XCTAssertTrue(r.info.isVolume)
    }
}
