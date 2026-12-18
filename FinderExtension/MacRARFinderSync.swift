import Cocoa
import FinderSync

/// Finder'ın ana sağ tık menüsüne MacRAR girdilerini ekler (Windows'taki gibi).
/// Eklenti korumalı (sandbox) çalışır: dosyalara dokunmaz, yalnızca seçilen yolları uygulamaya iletir.
/// Menü içeriği `FinderIntegration` (MacRARCore ile ortak kaynak) tarafından seçime göre belirlenir.
final class MacRARFinderSync: FIFinderSync {
    /// Logodan tek renkli simge (scripts/make_menu_icon.swift; siyah, saydam zemin).
    private static let glyph: NSImage? = {
        guard let url = Bundle.main.url(forResource: "MenuIcon", withExtension: "pdf") else { return nil }
        return NSImage(contentsOf: url)
    }()

    /// Menü girdisinin yanındaki simge, o anki temanın metin renginde.
    /// Finder eklentiden gelen görüntünün `isTemplate` işaretini korumuyor (siyah çizim koyu menüde soluk gri
    /// görünüyor); bu yüzden simge her menü açılışında temaya göre açık ya da koyu renge boyanır.
    /// Boyut noktadır (16 pt, menü yazısıyla aynı ölçek); her ekran ölçeği için ayrı piksel çizimi taşır
    /// (16, 32, 48 px): Finder hangi ekranda gösterirse o ölçeği seçer, büyütüp küçültmez.
    private static func icon() -> NSImage? {
        guard let glyph else { return nil }
        let dark = systemIsDark()
        let color = dark ? NSColor.white : NSColor(white: 0, alpha: 0.85)
        let points = NSSize(width: 16, height: 16)
        let image = NSImage(size: points)
        for scale in [1, 2, 3] {
            let px = 16 * scale
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let ctx = NSGraphicsContext(bitmapImageRep: rep) else { continue }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            let rect = NSRect(x: 0, y: 0, width: px, height: px)   // bağlam piksel biriminde
            glyph.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            NSGraphicsContext.restoreGraphicsState()
            rep.size = points
            image.addRepresentation(rep)
        }
        return image.representations.isEmpty ? nil : image
    }

    /// Sistem şu an koyu temada mı. Eklenti sürecinin kendi görünümü, eklenti açıldıktan sonra yapılan tema
    /// değişikliğini (ya da gün içinde otomatik geçişi) her zaman izlemeyebilir; koyu menüde siyah simge
    /// "boş" görünür. Bu yüzden önce sistemin genel ayarı her seferinde yeniden okunur.
    private static func systemIsDark() -> Bool {
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        if let style = CFPreferencesCopyAppValue("AppleInterfaceStyle" as CFString, kCFPreferencesAnyApplication) as? String {
            return style.caseInsensitiveCompare("Dark") == .orderedSame
        }
        // Anahtar yoksa açık tema; okunamıyorsa (korumalı ortam) sürecin kendi görünümü.
        if CFPreferencesCopyAppValue("AppleInterfaceStyleSwitchesAutomatically" as CFString, kCFPreferencesAnyApplication) != nil
            || CFPreferencesCopyAppValue("AppleLanguages" as CFString, kCFPreferencesAnyApplication) != nil {
            return false
        }
        return NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    override init() {
        super.init()
        // Tüm klasörlerde menü göster
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard menuKind == .contextualMenuForItems,
              let urls = FIFinderSyncController.default().selectedItemURLs(), !urls.isEmpty else { return nil }
        let menu = NSMenu(title: "")
        // rar kurulu değilse RAR sıkıştırma girdileri gösterilmez (durumu uygulama yazar; bkz. FinderState).
        let canRAR = FinderState.shouldOfferRARCompression()
        // Menü, uygulamada seçilen dilde (Ayarlar ▸ Genel ▸ Dil); sistem dili seçiliyse eklentinin kendi dili.
        let bundle = FinderState.readLanguage().flatMap { Bundle.main.path(forResource: $0, ofType: "lproj") }
            .flatMap(Bundle.init(path:)) ?? .main
        // Düzen (Ayarlar ▸ Finder ▸ Sağ tık menüsü): tek "MacRAR ▸" alt menüsü (varsayılan) ya da ayrı satırlar.
        let grouped = FinderState.readMenuStyle() == .submenu
        // Zaman damgalı girdiler oluşacak adı gösterir (Ayarlar ▸ Finder ▸ Hızlı sıkıştırma biçimi);
        // aynı an tıklamada uygulamaya iletilir, böylece menüdeki ad ile oluşan ad aynı olur.
        let date = Date()
        Self.menuDate = date
        let items = FinderIntegration.menuItems(for: urls, canCompressRAR: canRAR, prefixed: !grouped,
                                                stamp: FinderState.readStamp(), date: date, bundle: bundle)
        let icon = Self.icon()
        let target: NSMenu
        if grouped {
            let parent = NSMenuItem(title: "MacRAR", action: nil, keyEquivalent: "")
            parent.image = icon
            target = NSMenu(title: "MacRAR")
            parent.submenu = target
            menu.addItem(parent)
        } else {
            target = menu
        }
        for item in items {
            let mi = NSMenuItem(title: item.title, action: #selector(run(_:)), keyEquivalent: "")
            mi.target = self
            // Finder menü öğesini eklentiye geri gönderirken `representedObject` alanını TAŞIMIYOR;
            // yalnızca `tag` ve başlık ulaşır. Bu yüzden eylem, `allCases` içindeki sırasıyla iletilir.
            mi.tag = FinderAction.allCases.firstIndex(of: item.action) ?? -1
            if !grouped { mi.image = icon }   // alt menüde simge yalnızca üst girdide
            target.addItem(mi)
        }
        return menu
    }

    /// Son kurulan menünün anı (zaman damgalı ad bu anla gösterildi).
    private static var menuDate: Date?

    @objc private func run(_ sender: NSMenuItem) {
        let actions = FinderAction.allCases
        guard actions.indices.contains(sender.tag) else {
            NSLog("MacRARFinder: geçersiz eylem etiketi \(sender.tag)")
            return
        }
        guard let urls = FIFinderSyncController.default().selectedItemURLs(), !urls.isEmpty else {
            NSLog("MacRARFinder: seçili öğe alınamadı")
            return
        }
        guard let token = FinderToken.read() else {
            NSLog("MacRARFinder: gizli anahtar okunamadı (MacRAR henüz açılmadı mı?)")
            return
        }
        let action = actions[sender.tag]
        let stamped = action == .compressStamped || action == .compressZipStamped
        guard let url = FinderIntegration.commandURL(action: action, paths: urls.map(\.path), token: token,
                                                     date: stamped ? Self.menuDate : nil) else {
            NSLog("MacRARFinder: komut URL'si üretilemedi")
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        // Pencere gerektirmeyen işlerde MacRAR öne gelmez (açıksa ana penceresi Finder'ın önüne çıkıyordu).
        config.activates = action.needsWindow
        NSWorkspace.shared.open(url, configuration: config) { _, error in
            if let error { NSLog("MacRARFinder: uygulama açılamadı: \(error.localizedDescription)") }
        }
    }
}
