import Foundation

/// Çok parçalı RAR arşivlerinin parçalarını dosya adından tanır.
///
/// İki adlandırma vardır: yeni `ad.part1.rar`, `ad.part2.rar` … (başında sıfır olabilir: `part01`) ve eski
/// `ad.rar`, `ad.r00`, `ad.r01` … `unrar` hangi parça verilirse verilsin arşivin tamamını çıkardığından, aynı
/// arşivin birden çok parçası seçildiğinde arşiv yalnızca bir kez (ilk parçadan) işlenmelidir.
/// Yalnızca Foundation kullanır; Finder eklentisinde de derlenir (eklenti dosya varlığına bakamaz: `exists`).
public enum RarVolumes {
    public struct Volume: Equatable, Sendable {
        /// Aynı arşivin parçalarında ortak anahtar (klasör + temel ad, küçük harf).
        public let setKey: String
        /// Parçanın sırası: ilk parça 1 (eski adlandırmada `ad.rar` 1, `ad.r00` 2 …).
        public let index: Int
        /// Uzantısız ve parça eki olmadan arşiv adı (`ad`).
        public let baseName: String
        /// Aynı arşivin ilk parçasının olması gereken yolu.
        public let firstURL: URL
    }

    private static let newStyle = try! NSRegularExpression(pattern: #"^(.+)\.part([0-9]+)\.(rar)$"#, options: [.caseInsensitive])
    private static let oldStyleNumbered = try! NSRegularExpression(pattern: #"^(.+)\.([rR])([0-9]{2,3})$"#)

    /// Dosya adı bir RAR parçası adlandırmasına uyuyorsa parça bilgisi; uymuyorsa nil.
    /// Tek parçalı `ad.rar` da eski adlandırmanın ilk parçası sayılır (yanında `ad.r00` olabilir).
    public static func volume(of url: URL) -> Volume? {
        let name = url.lastPathComponent
        let dir = url.deletingLastPathComponent()
        let range = NSRange(name.startIndex..., in: name)

        if let m = newStyle.firstMatch(in: name, range: range),
           let baseR = Range(m.range(at: 1), in: name), let numR = Range(m.range(at: 2), in: name),
           let extR = Range(m.range(at: 3), in: name), let n = Int(name[numR]), n > 0 {
            let base = String(name[baseR])
            let width = name[numR].count
            let first = String(repeating: "0", count: max(0, width - 1)) + "1"
            let partWord = name[name.index(baseR.upperBound, offsetBy: 1)..<numR.lowerBound]   // "part" / "PART"
            return Volume(setKey: key(dir, base, "part"), index: n, baseName: base,
                          firstURL: dir.appendingPathComponent("\(base).\(partWord)\(first).\(name[extR])"))
        }
        if let m = oldStyleNumbered.firstMatch(in: name, range: range),
           let baseR = Range(m.range(at: 1), in: name), let rR = Range(m.range(at: 2), in: name),
           let numR = Range(m.range(at: 3), in: name), let n = Int(name[numR]) {
            let base = String(name[baseR])
            let ext = name[rR] == "R" ? "RAR" : "rar"
            return Volume(setKey: key(dir, base, "old"), index: n + 2, baseName: base,
                          firstURL: dir.appendingPathComponent("\(base).\(ext)"))
        }
        if url.pathExtension.lowercased() == "rar" {
            let base = url.deletingPathExtension().lastPathComponent
            return Volume(setKey: key(dir, base, "old"), index: 1, baseName: base, firstURL: url)
        }
        return nil
    }

    /// Parçanın ilk parçası (diskte varsa); değilse ya da parça değilse dosyanın kendisi.
    public static func firstVolume(of url: URL,
                                   exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        guard let v = volume(of: url), v.index > 1, exists(v.firstURL) else { return url }
        return v.firstURL
    }

    /// Aynı arşivin parçalarını teke indirir: her arşiv için ilk parça (diskte varsa; yoksa seçilenlerin en küçük
    /// sıralısı). Sıra, her arşivin seçimde ilk göründüğü yere göredir. Parça olmayan dosyalar olduğu gibi kalır.
    public static func collapse(_ urls: [URL],
                                exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> [URL] {
        var order: [String] = []
        var groups: [String: [(url: URL, volume: Volume?)]] = [:]
        for url in urls {
            let v = volume(of: url)
            let k = v?.setKey ?? "file:" + url.standardizedFileURL.path
            if groups[k] == nil { order.append(k) }
            groups[k, default: []].append((url, v))
        }
        return order.compactMap { k -> URL? in
            guard let items = groups[k], let firstItem = items.first else { return nil }
            guard let v = firstItem.volume else { return firstItem.url }
            if items.contains(where: { $0.volume?.index == 1 }) {
                return items.first(where: { $0.volume?.index == 1 })?.url
            }
            if exists(v.firstURL) { return v.firstURL }
            return items.min(by: { ($0.volume?.index ?? 0) < ($1.volume?.index ?? 0) })?.url
        }
    }

    private static func key(_ dir: URL, _ base: String, _ style: String) -> String {
        dir.standardizedFileURL.path.lowercased() + "/" + base.lowercased() + "#" + style
    }
}
