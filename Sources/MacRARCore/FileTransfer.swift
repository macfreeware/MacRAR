import Foundation

/// Kenar çubuğundaki bir yere bırakılan dosyaların taşınması ya da kopyalanması. Kurallar Finder'ınki gibidir;
/// tek fark, aynı adda bir öğe varsa sorulmaz: üzerine yazılmaz, yanına "ad 2" diye konur.
public enum FileTransfer {
    public enum Kind: Sendable { case move, copy }

    public enum Failure: Error, LocalizedError, Equatable {
        case intoItself(String)
        public var errorDescription: String? {
            switch self {
            case .intoItself(let name): String(localized: "“\(name)” kendi içine konamaz.")
            }
        }
    }

    /// Aynı birimde taşı, başka birime kopyala; ⌥ her zaman kopyalar, ⌘ her zaman taşır. Uygulamalar klasöründen
    /// sürüklenen uygulama yerinden oynatılmaz, kopyalanır.
    public static func kind(for sources: [URL], to folder: URL, option: Bool, command: Bool) -> Kind {
        if option { return .copy }
        if command { return .move }
        if sources.contains(where: { $0.deletingLastPathComponent().path == "/Applications" }) { return .copy }
        func volume(_ url: URL) -> NSObject? {
            (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        }
        guard let target = volume(folder) else { return .copy }
        return sources.allSatisfy { volume($0.deletingLastPathComponent()) == target } ? .move : .copy
    }

    /// `folder` içinde boş bir ad: "a.txt", doluysa "a 2.txt", "a 3.txt"… Klasör adındaki nokta uzantı sayılmaz.
    public static func freeURL(for name: String, isDirectory: Bool, in folder: URL) -> URL {
        let ns = name as NSString
        let hasExtension = !ns.pathExtension.isEmpty && (!isDirectory || ns.pathExtension.lowercased() == "app")
        let base = hasExtension ? ns.deletingPathExtension : name
        let suffix = hasExtension ? "." + ns.pathExtension : ""
        var candidate = folder.appendingPathComponent(name, isDirectory: isDirectory)
        var n = 2
        while exists(candidate) {
            candidate = folder.appendingPathComponent("\(base) \(n)\(suffix)", isDirectory: isDirectory)
            n += 1
        }
        return candidate
    }

    /// Öğeleri sırayla aktarır ve yeni yerlerini döndürür. Zaten o klasörde olan öğe taşınmaz.
    public static func transfer(_ sources: [URL], to folder: URL, kind: Kind) throws -> [URL] {
        let target = folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        // Önce hepsi denetlenir: hata olacaksa hiçbir şey yerinden oynamadan olsun.
        for source in sources {
            let parts = source.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            if target.starts(with: parts), isRealDirectory(source) { throw Failure.intoItself(source.lastPathComponent) }
        }
        var results: [URL] = []
        for source in sources {
            try Task.checkCancellation()
            let parent = source.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.pathComponents
            if kind == .move, parent == target { continue }
            let destination = freeURL(for: source.lastPathComponent, isDirectory: isRealDirectory(source), in: folder)
            switch kind {
            case .move: try FileManager.default.moveItem(at: source, to: destination)
            case .copy: try FileManager.default.copyItem(at: source, to: destination)
            }
            results.append(destination)
        }
        return results
    }

    /// Kırık sembolik bağlantıyı da görür (`fileExists` bağlantının hedefine bakar).
    private static func exists(_ url: URL) -> Bool { (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil }

    private static func isRealDirectory(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeDirectory
    }
}
