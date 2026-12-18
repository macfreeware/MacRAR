import XCTest
@testable import MacRARCore

final class FinderIntegrationTests: XCTestCase {
    func url(_ p: String) -> URL { URL(fileURLWithPath: p) }

    func testMenuForSingleArchive() {
        let m = FinderIntegration.menuItems(for: [url("/Users/x/İndirilenler/proje.rar")])
        XCTAssertEqual(m.map(\.action), [.open, .extractDialog, .extractHere, .extractFolder])
        XCTAssertTrue(m[3].title.contains("“proje/”"), m[3].title)
        XCTAssertTrue(m.allSatisfy { $0.title.hasPrefix("MacRAR · ") })
    }

    func testMenuForTarGzUsesBaseWithoutTar() {
        let m = FinderIntegration.menuItems(for: [url("/a/yedek.tar.gz")])
        XCTAssertTrue(m.last!.title.contains("“yedek/”"), m.last!.title)
    }

    func testMenuForMultipleArchives() {
        let m = FinderIntegration.menuItems(for: [url("/a/1.rar"), url("/a/2.zip")])
        XCTAssertEqual(m.last?.title, "MacRAR · Her birini kendi klasörüne Çıkar")
    }

    func testMenuForFolderAndFile() {
        let folder = URL(fileURLWithPath: "/Users/x/Fotoğraflar", isDirectory: true)
        let m = FinderIntegration.menuItems(for: [folder])
        XCTAssertEqual(m.map(\.action), [.add, .compress, .compressStamped, .compressZip, .compressZipStamped])
        XCTAssertEqual(m[1].title, "MacRAR · “Fotoğraflar.rar” olarak Sıkıştır")
        XCTAssertEqual(m[3].title, "MacRAR · “Fotoğraflar.zip” olarak Sıkıştır")
        XCTAssertEqual(m[4].title, "MacRAR · Zaman Damgalı ZIP’e Sıkıştır")

        let file = URL(fileURLWithPath: "/Users/x/rapor.final.pdf", isDirectory: false)
        XCTAssertEqual(FinderIntegration.menuItems(for: [file])[1].title, "MacRAR · “rapor.final.rar” olarak Sıkıştır")

        let multi = FinderIntegration.menuItems(for: [folder, file])
        XCTAssertEqual(multi[1].title, "MacRAR · RAR’a Sıkıştır")
        XCTAssertEqual(multi[3].title, "MacRAR · ZIP’e Sıkıştır")
    }

    func testRarCompressItemsAreHiddenWithoutRarButZipAndArchiveActionsRemain() {
        let folder = URL(fileURLWithPath: "/Users/x/Fotoğraflar", isDirectory: true)
        let without = FinderIntegration.menuItems(for: [folder], canCompressRAR: false)
        XCTAssertEqual(without.map(\.action), [.add, .compressZip, .compressZipStamped])
        XCTAssertFalse(without.contains { $0.title.contains("RAR’a") || $0.title.contains(".rar”") }, "RAR sıkıştırma başlıkları görünmemeli")
        // Arşiv seçiliyken (çıkarma girdileri) rar'dan bağımsızdır.
        let archive = FinderIntegration.menuItems(for: [url("/a/x.rar")], canCompressRAR: false)
        XCTAssertEqual(archive.map(\.action), [.open, .extractDialog, .extractHere, .extractFolder])
    }

    func testMixedArchiveAndFileShowsCompressGroup() {
        let m = FinderIntegration.menuItems(for: [url("/a/x.rar"), url("/a/not.txt")])
        XCTAssertEqual(m.map(\.action), [.add, .compress, .compressStamped, .compressZip, .compressZipStamped])
    }

    func testEmptySelectionHasNoMenu() {
        XCTAssertTrue(FinderIntegration.menuItems(for: []).isEmpty)
    }

    func testCommandURLRoundTripWithUnicodeSpacesAndSpecialChars() throws {
        let paths = ["/Users/x/Belgeler/rapor özet & final #1.pdf", "/Users/x/Klasör (kopya)/a=b?c.txt"]
        let u = try XCTUnwrap(FinderIntegration.commandURL(action: .compress, paths: paths, token: "T0K3N"))
        let parsed = try XCTUnwrap(FinderIntegration.parse(u, expectedToken: "T0K3N"))
        XCTAssertEqual(parsed.action, .compress)
        XCTAssertEqual(parsed.files.map(\.path), paths)
    }

    func testParseRejectsWrongOrMissingToken() throws {
        let u = try XCTUnwrap(FinderIntegration.commandURL(action: .extractHere, paths: ["/a/b.rar"], token: "dogru"))
        XCTAssertNil(FinderIntegration.parse(u, expectedToken: "yanlis"))
        XCTAssertNil(FinderIntegration.parse(u, expectedToken: nil), "anahtarsız (geliştirme) derlemede komut kabul edilmemeli")
        XCTAssertNil(FinderIntegration.parse(u, expectedToken: ""))
        let noToken = URL(string: "macrar://extractHere?p=/a/b.rar")!
        XCTAssertNil(FinderIntegration.parse(noToken, expectedToken: "dogru"))
    }

    /// Sistem URL ana makine adını küçültebilir ("extractHere" → "extracthere"); yine de çözülmeli.
    func testParseIsCaseInsensitiveForAction() throws {
        for a in FinderAction.allCases {
            let u = URL(string: "macrar://\(a.rawValue.lowercased())?t=k&p=/a/b")!
            XCTAssertEqual(FinderIntegration.parse(u, expectedToken: "k")?.action, a, a.rawValue)
        }
    }

    /// Eylemler sırasıyla etiketlenir; etiket → eylem eşlemesi eklentide kullanılıyor.
    func testActionTagsAreStableIndexes() {
        XCTAssertEqual(FinderAction.allCases.count, 9)
        // Eski eylemlerin sırası değişmemeli (eklenti etiketi sıraya dayanır): yenileri yalnızca sona eklenir.
        XCTAssertEqual(Array(FinderAction.allCases.prefix(7)),
                       [.add, .compress, .compressStamped, .open, .extractDialog, .extractHere, .extractFolder])
        for (i, a) in FinderAction.allCases.enumerated() { XCTAssertEqual(FinderAction.allCases[i], a) }
    }

    func testParseRejectsMalformedInput() throws {
        let t = "k"
        XCTAssertNil(FinderIntegration.parse(URL(string: "macrar://bilinmeyen?t=k&p=/a")!, expectedToken: t))
        XCTAssertNil(FinderIntegration.parse(URL(string: "macrar://compress?t=k")!, expectedToken: t), "yol yok")
        XCTAssertNil(FinderIntegration.parse(URL(string: "macrar://compress?t=k&p=goreli/yol")!, expectedToken: t), "göreli yol")
        XCTAssertNil(FinderIntegration.parse(URL(string: "https://compress?t=k&p=/a")!, expectedToken: t))
        // ".." bileşenleri temizlenir
        let ok = try XCTUnwrap(FinderIntegration.parse(URL(string: "macrar://compress?t=k&p=/a/b/../c.txt")!, expectedToken: t))
        XCTAssertEqual(ok.files.first?.path, "/a/c.txt")
    }

    // MARK: FinderState (uygulama → eklenti durum dosyası)

    private func tempHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("macrar-state-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: FinderToken.directoryURL(home: home), withIntermediateDirectories: true)
        return home
    }

    func testFinderStateRoundTripAndUnknownWhenMissing() throws {
        let home = try tempHome(); defer { try? FileManager.default.removeItem(at: home) }
        XCTAssertNil(FinderState.readCanCompressRAR(home: home))
        XCTAssertTrue(FinderState.writeCanCompressRAR(true, home: home))
        XCTAssertEqual(FinderState.readCanCompressRAR(home: home), true)
        XCTAssertTrue(FinderState.writeCanCompressRAR(false, home: home))
        XCTAssertEqual(FinderState.readCanCompressRAR(home: home), false)
        try "çöp".write(to: FinderState.fileURL(home: home), atomically: true, encoding: .utf8)
        XCTAssertNil(FinderState.readCanCompressRAR(home: home), "bozuk dosya bilinmiyor sayılmalı")
    }

    func testMenuStyleDefaultsToSubmenuAndRoundTrips() throws {
        let home = try tempHome(); defer { try? FileManager.default.removeItem(at: home) }
        XCTAssertEqual(FinderState.readMenuStyle(home: home), .submenu, "dosya yoksa tek grup")
        FinderState.writeCanCompressRAR(true, language: "en", menuStyle: .flat, home: home)
        XCTAssertEqual(FinderState.readMenuStyle(home: home), .flat)
        XCTAssertEqual(FinderState.readLanguage(home: home), "en")
        XCTAssertEqual(FinderState.readCanCompressRAR(home: home), true)
        FinderState.writeCanCompressRAR(true, home: home)
        XCTAssertEqual(FinderState.readMenuStyle(home: home), .submenu)
        try "rar=1\nmenu=bilinmeyen\n".write(to: FinderState.fileURL(home: home), atomically: true, encoding: .utf8)
        XCTAssertEqual(FinderState.readMenuStyle(home: home), .submenu, "tanınmayan değer varsayılana düşmeli")
    }

    func testMenuItemTitlesWithoutPrefixForSubmenu() {
        let flat = FinderIntegration.menuItems(for: [url("/a/not.txt")])
        let grouped = FinderIntegration.menuItems(for: [url("/a/not.txt")], prefixed: false)
        XCTAssertEqual(flat.map(\.action), grouped.map(\.action))
        XCTAssertTrue(flat.allSatisfy { $0.title.hasPrefix("MacRAR · ") })
        XCTAssertFalse(grouped.contains { $0.title.contains("MacRAR") })
    }

    func testFinderStateDoesNotCreateTheDirectory() {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("macrar-nostate-\(UUID().uuidString)")
        XCTAssertFalse(FinderState.writeCanCompressRAR(true, home: home))
        XCTAssertFalse(FileManager.default.fileExists(atPath: FinderToken.directoryURL(home: home).path),
                       "testler/ilk açılış öncesi kullanıcı klasörüne bir şey oluşturulmamalı")
    }

    func testOfferRARCompressionLogic() throws {
        let home = try tempHome(); defer { try? FileManager.default.removeItem(at: home) }
        let none: (String) -> Bool = { _ in false }
        XCTAssertFalse(FinderState.shouldOfferRARCompression(home: home, exists: none), "durum bilinmiyor + rar yok → gizle")
        FinderState.writeCanCompressRAR(false, home: home)
        XCTAssertFalse(FinderState.shouldOfferRARCompression(home: home, exists: none))
        FinderState.writeCanCompressRAR(true, home: home)
        XCTAssertTrue(FinderState.shouldOfferRARCompression(home: home, exists: none), "uygulama rar var dedi")
        FinderState.writeCanCompressRAR(false, home: home)
        XCTAssertTrue(FinderState.shouldOfferRARCompression(home: home, exists: { $0 == "/usr/local/bin/rar" }),
                      "uygulama kapalıyken rar sonradan kurulduysa menü görünmeli")
        XCTAssertTrue(FinderState.rarCandidatePaths(home: home).contains { $0.hasSuffix("MacRAR/tools/rar/rar") })
    }

    // MARK: Zaman damgalı ad menüde

    func testStampedTitlesShowTheFileNameFromSettings() {
        let date = Date(timeIntervalSince1970: 1_797_625_020)   // 2026-12-18 20:57:00 UTC
        let tz = TimeZone.current
        let stampText = ArchiveNaming.timestamp(pattern: "yyyy-MM-dd_HH-mm-ss", date: date, timeZone: tz)
        let items = FinderIntegration.menuItems(for: [url("/a/Belge.txt")], prefixed: false,
                                                stamp: ("yyyy-MM-dd_HH-mm-ss", "_"), date: date)
        XCTAssertEqual(items.first { $0.action == .compressStamped }?.title, "“Belge_\(stampText).rar” olarak Sıkıştır")
        XCTAssertEqual(items.first { $0.action == .compressZipStamped }?.title, "“Belge_\(stampText).zip” olarak Sıkıştır")
        // Klasörde uzantı silinmez; birden çok öğede üst klasör adı kullanılır (uygulamadaki kural).
        let folder = FinderIntegration.menuItems(for: [URL(fileURLWithPath: "/a/Proje.v2", isDirectory: true)],
                                                 prefixed: false, stamp: ("yyyyMMdd", ""), date: date)
        XCTAssertEqual(folder.first { $0.action == .compressZipStamped }?.title,
                       "“Proje.v2\(ArchiveNaming.timestamp(pattern: "yyyyMMdd", date: date)).zip” olarak Sıkıştır")
        let multi = FinderIntegration.menuItems(for: [url("/a/Raporlar/x.txt"), url("/a/Raporlar/y.txt")],
                                                prefixed: false, stamp: ("yyyyMMdd", "-"), date: date)
        XCTAssertEqual(multi.first { $0.action == .compressStamped }?.title,
                       "“Raporlar-\(ArchiveNaming.timestamp(pattern: "yyyyMMdd", date: date)).rar” olarak Sıkıştır")
        // Damga verilmezse eski genel başlık.
        XCTAssertEqual(FinderIntegration.menuItems(for: [url("/a/Belge.txt")], prefixed: false)
                        .first { $0.action == .compressStamped }?.title, "Zaman Damgalı RAR’a Sıkıştır")
    }

    func testStampedNameMatchesQuickCompressRule() {
        let date = Date(timeIntervalSince1970: 1_797_625_020)
        let sources = [url("/a/Belge.txt")]
        XCTAssertEqual(FinderIntegration.stampedFileName(for: sources, stamp: ("yyyyMMddHHmmss", "-"), ext: "rar", date: date),
                       ArchiveNaming.fileName(base: ArchiveNaming.baseName(for: sources, isDirectory: { _ in false }),
                                              stamp: ("yyyyMMddHHmmss", "-"), ext: "rar", date: date))
    }

    func testStampSettingsRoundTripThroughFinderState() throws {
        let home = try tempHome(); defer { try? FileManager.default.removeItem(at: home) }
        XCTAssertTrue(FinderState.readStamp(home: home) == (ArchiveNaming.defaultPattern, ArchiveNaming.defaultSeparator))
        FinderState.writeCanCompressRAR(true, stamp: ("yyyy-MM-dd HH.mm.ss", " "), home: home)
        XCTAssertTrue(FinderState.readStamp(home: home) == ("yyyy-MM-dd HH.mm.ss", " "), "boşluklar korunmalı")
        FinderState.writeCanCompressRAR(true, stamp: ("yyyyMMdd", ""), home: home)
        XCTAssertTrue(FinderState.readStamp(home: home) == ("yyyyMMdd", ""), "boş ayırıcı")
        XCTAssertEqual(FinderState.readMenuStyle(home: home), .submenu)
        try "rar=1\nstamp=   \nsep=?\n".write(to: FinderState.fileURL(home: home), atomically: true, encoding: .utf8)
        XCTAssertTrue(FinderState.readStamp(home: home) == (ArchiveNaming.defaultPattern, ArchiveNaming.defaultSeparator),
                      "geçersiz değerler varsayılana düşmeli")
    }

    func testMenuDateIsPassedAndCheckedForAge() throws {
        let now = Date(timeIntervalSince1970: 1_797_625_020)
        let shown = now.addingTimeInterval(-5)
        let u = try XCTUnwrap(FinderIntegration.commandURL(action: .compressStamped, paths: ["/a/x"], token: "k", date: shown))
        XCTAssertEqual(FinderIntegration.menuDate(in: u, now: now), shown)
        XCTAssertNotNil(FinderIntegration.parse(u, expectedToken: "k"), "d alanı komutu bozmamalı")
        XCTAssertNil(FinderIntegration.menuDate(in: u, now: now.addingTimeInterval(3600)), "çok eski an kullanılmaz")
        XCTAssertNil(FinderIntegration.menuDate(in: u, now: now.addingTimeInterval(-600)), "gelecekteki an kullanılmaz")
        let plain = try XCTUnwrap(FinderIntegration.commandURL(action: .compress, paths: ["/a/x"], token: "k"))
        XCTAssertNil(FinderIntegration.menuDate(in: plain, now: now))
    }

    func testOnlyDialogActionsBringMacRARToFront() {
        XCTAssertEqual(Set(FinderAction.allCases.filter(\.needsWindow)), [.add, .open, .extractDialog])
    }
}
