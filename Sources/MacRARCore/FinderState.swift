import Foundation

/// Finder sağ tık menüsünde MacRAR girdilerinin düzeni.
public enum FinderMenuStyle: String, CaseIterable, Sendable {
    /// Tek bir "MacRAR ▸" alt menüsü (varsayılan).
    case submenu
    /// Her girdi ana menüde, "MacRAR · " ön ekiyle ayrı satır.
    case flat

    public static let defaultsKey = "finderMenuStyle"
    public static let `default`: FinderMenuStyle = .submenu
}

/// Uygulamanın Finder eklentisine bıraktığı durum bilgisi (`~/Library/Application Support/MacRAR/finder.state`).
///
/// Eklenti korumalı (sandbox) çalıştığından `rar`'ın kurulu olup olmadığını kendisi güvenle belirleyemez; uygulama araçları
/// her algıladığında sonucu buraya yazar, eklenti sağ tık menüsünü kurarken okur. Eklenti yalnızca okur
/// (bkz. FinderSync.entitlements). Hem uygulamada hem eklentide derlenir; yalnızca Foundation kullanır.
public enum FinderState {
    public static let fileName = "finder.state"

    public static func fileURL(home: URL = FinderToken.realHome()) -> URL {
        FinderToken.directoryURL(home: home).appendingPathComponent(fileName)
    }

    /// `rar`'ın (RAR oluşturabilen araç) varlığını, uygulamada seçilen arayüz dilini (nil: sistem dili) ve menü düzenini yazar.
    /// Klasör yoksa (uygulama henüz ilk açılış hazırlığını yapmadı ya da testler) hiçbir şey oluşturmaz. Başarıyı döndürür.
    @discardableResult
    /// `stamp`: hızlı sıkıştırmanın zaman damgası deseni ve ayırıcısı (Ayarlar ▸ Finder); menü zaman damgalı adı gösterir.
    public static func writeCanCompressRAR(_ value: Bool, language: String? = nil, menuStyle: FinderMenuStyle = .default,
                                           stamp: (pattern: String, separator: String)? = nil,
                                           home: URL = FinderToken.realHome()) -> Bool {
        let dir = FinderToken.directoryURL(home: home)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { return false }
        var text = "rar=\(value ? 1 : 0)\n" + (language.map { "lang=\($0)\n" } ?? "") + "menu=\(menuStyle.rawValue)\n"
        if let stamp {
            // Satır sonu içeremezler; boşluk anlamlı olduğundan okurken kırpılmaz.
            text += "stamp=\(stamp.pattern.replacingOccurrences(of: "\n", with: ""))\n"
            text += "sep=\(stamp.separator.replacingOccurrences(of: "\n", with: ""))\n"
        }
        let data = Data(text.utf8)
        return (try? data.write(to: fileURL(home: home), options: .atomic)) != nil
    }

    /// nil: bilinmiyor (dosya yok/bozuk).
    public static func readCanCompressRAR(home: URL = FinderToken.realHome()) -> Bool? {
        guard let data = try? Data(contentsOf: fileURL(home: home)),
              let text = String(data: data, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n") {
            if line.trimmingCharacters(in: .whitespaces) == "rar=1" { return true }
            if line.trimmingCharacters(in: .whitespaces) == "rar=0" { return false }
        }
        return nil
    }

    /// Uygulamada seçilen arayüz dili ("tr", "en"); sistem dili seçiliyse ya da bilinmiyorsa nil.
    public static func readLanguage(home: URL = FinderToken.realHome()) -> String? {
        guard let data = try? Data(contentsOf: fileURL(home: home)),
              let text = String(data: data, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n") {
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("lang="), l.count > 5 { return String(l.dropFirst(5)) }
        }
        return nil
    }

    /// Uygulamada seçilen menü düzeni; dosya yoksa ya da değer tanınmıyorsa varsayılan (tek alt menü).
    public static func readMenuStyle(home: URL = FinderToken.realHome()) -> FinderMenuStyle {
        guard let data = try? Data(contentsOf: fileURL(home: home)),
              let text = String(data: data, encoding: .utf8) else { return .default }
        for line in text.split(separator: "\n") {
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("menu=") { return FinderMenuStyle(rawValue: String(l.dropFirst(5))) ?? .default }
        }
        return .default
    }

    /// Hızlı sıkıştırmanın zaman damgası deseni ve ayırıcısı; yazılmamışsa ya da geçersizse varsayılanlar.
    public static func readStamp(home: URL = FinderToken.realHome()) -> (pattern: String, separator: String) {
        var pattern: String?, separator: String?
        if let data = try? Data(contentsOf: fileURL(home: home)), let text = String(data: data, encoding: .utf8) {
            for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
                if line.hasPrefix("stamp=") { pattern = String(line.dropFirst(6)) }
                if line.hasPrefix("sep=") { separator = String(line.dropFirst(4)) }
            }
        }
        return ArchiveNaming.effectiveStamp(pattern: pattern, separator: separator)
    }

    /// Eklentinin (uygulama çalışmasa da) bakabileceği bilinen `rar` konumları.
    public static func rarCandidatePaths(home: URL = FinderToken.realHome()) -> [String] {
        ["/opt/homebrew/bin/rar", "/usr/local/bin/rar", "/opt/local/bin/rar",
         FinderToken.directoryURL(home: home).appendingPathComponent("tools/rar/rar").path]
    }

    /// Menüde RAR sıkıştırma girdileri gösterilsin mi: uygulamanın yazdığı durum "var" diyorsa ya da bilinen bir
    /// konumda `rar` varsa (örn. uygulama kapalıyken Homebrew ile kurulduysa). Durum bilinmiyorsa gizlenir.
    public static func shouldOfferRARCompression(home: URL = FinderToken.realHome(),
                                                 exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Bool {
        if readCanCompressRAR(home: home) == true { return true }
        return rarCandidatePaths(home: home).contains(where: exists)
    }
}
