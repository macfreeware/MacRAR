import SwiftUI
import AppKit
import MacRARCore

/// Açık ana pencereler. Her pencerenin kendi `AppModel`'i vardır: klasörü, arşivi, parolası, geçmişi ve işlemi ayrıdır.
/// Birinci pencerenin modeli (`AppModel.shared`) uygulama boyunca durur; Finder'dan gelen işler de onda yürür.
@MainActor
@Observable
final class AppWindows {
    static let shared = AppWindows()

    struct Extra: Identifiable {
        let id: UUID
        let model: AppModel
    }

    /// Birinci pencere dışındaki pencereler.
    private(set) var extras: [Extra] = []
    private var current: AppModel?
    /// Az önce öne getirilen pencere (bkz. `focus`).
    @ObservationIgnored private var focusing: (model: AppModel, until: Date)?
    /// Kullanıcı birinci pencereyi kapattı ama başka pencereler açık.
    private(set) var primaryClosed = false
    /// SwiftUI'nin pencere açma işlemleri; ilk pencere görününce verilir (testlerde boş kalır).
    @ObservationIgnored var openExtraWindow: ((UUID) -> Void)?
    @ObservationIgnored var openPrimaryWindow: (() -> Void)?

    var models: [AppModel] { [.shared] + extras.map(\.model) }

    /// Menü komutlarının uygulandığı pencere: en son öne gelen ana pencere (Hakkında, Ayarlar vb. sayılmaz).
    var active: AppModel { current ?? extras.last.flatMap { primaryClosed ? $0.model : nil } ?? .shared }

    func model(id: UUID) -> AppModel? { extras.first { $0.id == id }?.model }
    func model(for window: NSWindow) -> AppModel? { models.first { $0.mainWindow === window } }

    /// Arşivi gösteren ya da şu an açan pencere.
    func model(showing archive: URL) -> AppModel? {
        let path = archive.resolvingSymlinksInPath().path
        return models.first { ($0.loadingArchive ?? $0.archiveURL)?.resolvingSymlinksInPath().path == path }
    }

    /// Güncelleme bütün pencereleri kapatır; hiçbirinde iş ya da diyalog olmamalı.
    var isIdleForUpdate: Bool { models.allSatisfy(\.isIdleForUpdate) }

    // MARK: Pencere olayları

    func start() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main) { note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated { if let window { AppWindows.shared.becameMain(window) } }
        }
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated { if let window { AppWindows.shared.willClose(window) } }
        }
    }

    /// Ana pencerenin içeriği bir pencereye yerleşti.
    func attach(_ window: NSWindow, to model: AppModel) {
        model.mainWindow = window
        if model.isPrimary { primaryClosed = false }
        if window.isMainWindow { current = model }
    }

    private func becameMain(_ window: NSWindow) {
        guard let model = model(for: window) else { return }
        if model.isPrimary { primaryClosed = false }
        if let focusing, focusing.until > Date(), focusing.model !== model { DispatchQueue.main.async { self.raiseFocused() } }
        if current !== model { current = model }
    }

    private func willClose(_ window: NSWindow) {
        guard let model = model(for: window) else { return }
        // SwiftUI dosya açma olayında pencereyi bir an kapatıp yeniden gösterebiliyor; yalnızca gerçek kapanış sayılır.
        DispatchQueue.main.async { [weak window] in
            if window?.isVisible != true { self.closed(model) }
        }
    }

    /// Kapanan pencerede süren iş iptal edilir. Birinci pencere yeniden açılabildiği için boş duruma döner; Finder'dan
    /// gelen iş ise sürer.
    func closed(_ model: AppModel) {
        if current === model { current = nil }
        if model.isPrimary {
            guard !extras.isEmpty else { return }   // son pencere: uygulama kapanıyor
            primaryClosed = true
        } else {
            extras.removeAll { $0.model === model }
        }
        if model.operation?.isRunning == true, !(model.isPrimary && model.finderWorkInProgress) { model.dismissOperation() }
        if model.isPrimary, model.isInArchive { model.closeArchive() }
        AppModel.shared.scheduleQuickSessionEnd()
    }

    // MARK: Açma

    /// Etkin pencerenin klasörünü gösteren yeni bir pencere.
    @discardableResult
    func newWindow() -> AppModel {
        focusing = nil
        let extra = Extra(id: UUID(), model: AppModel(like: active))
        extras.append(extra)
        openExtraWindow?(extra.id)
        return extra.model
    }

    /// Finder'dan, Dock'tan ya da Aç… komutundan gelen dosya. Arşiv zaten açıksa penceresi öne gelir; değilse boştaki
    /// bir pencerede, hiçbiri boşta değilse yeni pencerede açılır. Böylece açık bir arşivin yerine başkası geçmez.
    func open(_ url: URL) {
        if ArchiveTypes.isArchive(url) || ArchiveService.engine(for: url) == .rar,
           let model = model(showing: RarVolumes.firstVolume(of: url)) {
            if model.isFree(ignoringArchive: true) { model.reloadCurrent() }   // dosya bu arada değişmiş olabilir
            return focus(model)
        }
        if let model = freeModel {
            model.handleOpen([url])
            focus(model)
        } else {
            newWindow().handleOpen([url])
            Self.activateApp()
        }
    }

    /// Listedeki klasör ya da arşivi her durumda yeni pencerede açar.
    func openInNewWindow(_ url: URL) {
        if let model = model(showing: RarVolumes.firstVolume(of: url)) { return focus(model) }
        newWindow().handleOpen([url])
    }

    var freeModel: AppModel? {
        ([active] + models).first { $0.isFree(ignoringArchive: false) }
    }

    func focus(_ model: AppModel) {
        if model.isPrimary {
            model.endQuickSessionTakeover()
            model.revealMainWindows()
            if primaryClosed { openPrimaryWindow?() }
        }
        Self.activateApp()
        // Uygulama etkinleşirken SwiftUI ve macOS başka pencereleri de art arda öne getiriyor; kısa bir süre istenen
        // pencere yeniden en öne alınır.
        focusing = (model, Date().addingTimeInterval(0.6))
        for delay in [0, 0.15, 0.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.raiseFocused() }
        }
    }

    private func raiseFocused() {
        guard let focusing, focusing.until > Date(), let window = focusing.model.mainWindow else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    /// `activate` başka bir uygulama (Finder) etkinken çoğu zaman işe yaramıyor; LaunchServices'in "yeniden aç" yolu garantidir.
    static func activateApp() {
        if AppModel.isReopenable(bundleURL: Bundle.main.bundleURL), !NSApplication.shared.isActive {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config)
        }
        NSApplication.shared.activate()
    }
}

/// Birinci pencere dışındaki pencerelerin içeriği. Kapanan pencerenin modeli kayıttan çıktığında boş kalır.
struct ExtraWindowView: View {
    let id: UUID?

    var body: some View {
        if let model = id.flatMap({ AppWindows.shared.model(id: $0) }) {
            MainView(model: model).frame(minWidth: 880, minHeight: 540)
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        }
    }
}
