import AppKit
import MacRARCore

/// Geri/ileri geçmişi (Finder gibi): gezilen klasörler ve açık arşivlerin içindeki klasörler.
struct NavigationHistory {
    enum Location: Equatable {
        case folder(String)
        case archive(String, inside: String)

        /// Diskteki klasör ya da arşiv; silinmiş ya da çıkarılmış diskteki yerler atlanır.
        var path: String {
            switch self {
            case .folder(let path), .archive(let path, _): path
            }
        }
    }

    private(set) var back: [Location] = []
    private(set) var forward: [Location] = []
    static let limit = 100

    mutating func visited(from old: Location, to new: Location) {
        guard old != new else { return }
        back.append(old)
        if back.count > Self.limit { back.removeFirst() }
        forward = []
    }

    /// Geçmişten bir adım alır; şimdiki yer öbür yöne eklenir. Artık var olmayan yerler geçmişten düşer.
    mutating func step(back goingBack: Bool, from current: Location, exists: (String) -> Bool) -> Location? {
        var source = goingBack ? back : forward
        var target: Location?
        while target == nil, let last = source.popLast() {
            if last != current, exists(last.path) { target = last }
        }
        if goingBack { back = source } else { forward = source }
        guard let target else { return nil }
        if goingBack { forward.append(current) } else { back.append(current) }
        return target
    }
}

extension AppModel {
    var location: NavigationHistory.Location {
        if let archiveURL { return .archive(archiveURL.path, inside: archivePath) }
        return .folder(folderURL.path)
    }

    private var canNavigate: Bool { !isLoading && !isRestoringLocation && operation == nil && sheet == nil && alert == nil }
    var canGoBack: Bool { !history.back.isEmpty && canNavigate }
    var canGoForward: Bool { !history.forward.isEmpty && canNavigate }

    func goBack() { Task { await go(back: true) } }
    func goForward() { Task { await go(back: false) } }

    func go(back: Bool) async {
        guard back ? canGoBack : canGoForward else { return }
        let old = location, previous = history
        guard let target = history.step(back: back, from: old, exists: { FileManager.default.fileExists(atPath: $0) }) else { return }
        isRestoringLocation = true
        defer { isRestoringLocation = false }
        switch target {
        case .folder(let path):
            openFolder(URL(fileURLWithPath: path, isDirectory: true))
            // Üst klasöre dönülüyorsa içinden çıkılan klasör ya da arşiv seçili gelsin.
            let child = URL(fileURLWithPath: old.path)
            if child.deletingLastPathComponent().path == path { selectFile(child) }
        case .archive(let path, let inside):
            if archiveURL?.path != path { await loadArchive(URL(fileURLWithPath: path)) }
            guard archiveURL?.path == path else { history = previous; return }   // parola girilmedi ya da arşiv açılamadı
            if hasArchiveFolder(inside) { enterArchivePath(inside) }
        }
    }

    /// İzleme dörtgeninde üç parmakla kaydırma (Sistem Ayarları ▸ İzleme Dörtgeni ▸ Sayfalar arasında kaydır) ve farenin
    /// geri/ileri düğmeleri. Yalnızca ana pencerede; olay başka pencereler için olduğu gibi geçer.
    func startNavigationGestures() {
        NSEvent.addLocalMonitorForEvents(matching: [.swipe, .otherMouseUp]) { received in
            nonisolated(unsafe) let event = received   // yerel izleyici her zaman ana iş parçacığında çağrılır
            nonisolated(unsafe) var result: NSEvent? = event
            MainActor.assumeIsolated {
                guard let window = event.window, window === AppModel.shared.mainWindow, window.attachedSheet == nil,
                      let back = Self.navigationDirection(type: event.type, deltaX: event.type == .swipe ? event.deltaX : 0,
                                                          button: event.type == .otherMouseUp ? event.buttonNumber : 0)
                else { return }
                if back { AppModel.shared.goBack() } else { AppModel.shared.goForward() }
                result = nil
            }
            return result
        }
    }

    /// true: geri, false: ileri, nil: gezinme olayı değil. macOS'ta `swipe` olayının artı `deltaX` değeri geri demektir.
    nonisolated static func navigationDirection(type: NSEvent.EventType, deltaX: CGFloat, button: Int) -> Bool? {
        switch type {
        case .swipe where deltaX != 0: deltaX > 0
        case .otherMouseUp where button == 3: true
        case .otherMouseUp where button == 4: false
        default: nil
        }
    }
}
