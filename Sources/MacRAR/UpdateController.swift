import SwiftUI
import AppKit
import MacRARCore

/// GitLab'dan kendini güncellemenin arayüz akışı: denetleme, sorma, kurma ve yeniden açılma.
/// Pencere kipsizdir (modal değil): Finder'dan gelen bir komut, kullanıcı karar verene dek bekletilmez.
@MainActor
@Observable
final class UpdateController {
    static let shared = UpdateController()

    enum Phase: Equatable {
        case idle
        case offer(UpdateRelease)
        case working(String)
        case message(title: String, detail: String, page: URL?)
    }

    private(set) var phase = Phase.idle
    /// Hakkında penceresinde düğmenin altında yazan sonuç.
    var aboutResult: String?
    private(set) var isChecking = false

    @ObservationIgnored private var installTask: Task<Void, Never>?
    @ObservationIgnored private var checkTask: Task<Outcome, Never>?
    @ObservationIgnored private var offerTask: Task<Void, Never>?
    @ObservationIgnored private var notifyTask: Task<Void, Never>?
    @ObservationIgnored private var lastAttempt: Date?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let defaults = UserDefaults.standard

    private enum Key {
        static let autoCheck = "updateAutoCheck"
        static let lastCheck = "updateLastCheck"
        static let skipped = "updateSkippedVersion"
        /// Denetimde bulunan yeni sürüm ve en son ne zaman sorulduğu.
        static let pending = "updatePendingRelease"
        static let lastOffer = "updateLastOffer"
        /// Bildirimi gönderilen son sürüm ve bildirim izninin en son ne zaman sorulduğu.
        static let notified = "updateNotifiedVersion"
        static let lastPermissionRequest = "updateNotificationAsked"
    }

    private var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
    private var isTurkish: Bool { Bundle.main.preferredLocalizations.first == "tr" }

    func whatsNew(in release: UpdateRelease) -> String { UpdateInfo.whatsNew(in: release.notes, turkish: isTurkish) }
    var canInstallHere: Bool { Updater.canReplaceApp(at: Bundle.main.bundleURL) }

    // MARK: Denetleme

    /// Açılışta hemen, saatte bir ve uygulama öne gelince bakar; asıl sıklığı `checkAutomatically` belirler.
    /// MacRAR çoğu zaman birkaç saniye açık kalır ya da Finder işi bitince kapanır; bu yüzden denetim ne beklemeye ne de
    /// pencereye bağlıdır. Bulunan sürüm saklanır ve uygun ilk anda sorulur.
    func startAutomaticChecks() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        #if DEBUG
        guard Updater.testURL != nil else { return }
        #endif
        UpdateNotification.shared.activate { [weak self] in self?.notificationClicked() }
        checkAutomatically()
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkAutomatically() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkAutomatically() }
        }
    }

    /// Ayar açıksa ve son denetimden bir gün geçtiyse sessizce bakar; saklanan yeni sürüm varsa uygun anda sorar.
    func checkAutomatically() {
        guard autoCheckEnabled else { return }
        let attemptedRecently = lastAttempt.map { Date().timeIntervalSince($0) < 600 } ?? false   // çevrimdışıyken sık denemesin
        guard UpdateInfo.isDue(last: storedDate(Key.lastCheck)), !attemptedRecently else { return offerWhenPossible() }
        lastAttempt = Date()
        Task {
            _ = await check()
            offerWhenPossible()
        }
    }

    /// Finder işi bitip uygulama kapanmadan önce süren denetime ve bildirime kısa bir süre tanır.
    func waitForRunningCheck(atMost seconds: Double) async {
        let deadline = Date().addingTimeInterval(seconds)
        while isChecking || offerTask != nil || notifyTask != nil, Date() < deadline { try? await Task.sleep(for: .milliseconds(100)) }
    }

    private var autoCheckEnabled: Bool { defaults.object(forKey: Key.autoCheck) as? Bool ?? true }
    private func storedDate(_ key: String) -> Date { Date(timeIntervalSince1970: defaults.double(forKey: key)) }

    /// Son denetimde bulunup saklanan, kurulu olandan yeni sürüm.
    private var pendingRelease: UpdateRelease? {
        guard let release = defaults.data(forKey: Key.pending)
                .flatMap({ UpdateInfo.restore($0, allowFileURLs: Updater.testURL != nil) }),
              UpdateInfo.isNewer(release.version, than: currentVersion) else { return nil }
        return release
    }

    /// Şimdi sorulması gereken sürüm: atlanmamış ve son bir günde sorulmamış.
    private var releaseToOffer: UpdateRelease? {
        guard autoCheckEnabled, UpdateInfo.isDue(last: storedDate(Key.lastOffer)),
              let release = pendingRelease,
              defaults.string(forKey: Key.skipped) != release.version else { return nil }
        return release
    }

    /// Kullanıcı MacRAR penceresindeyken sorar; iş ya da diyalog varsa bitmesini bekler. Finder işlerinde ve uygulama
    /// arkadayken araya girmez: sürüm saklı kalır, uygulama bir sonraki kez öne gelince sorulur. Pencere hiç yoksa
    /// bildirimle haber verilir.
    private func offerWhenPossible() {
        guard offerTask == nil else { return }
        offerTask = Task {
            defer { offerTask = nil }
            let model = AppModel.shared
            while phase == .idle, let release = releaseToOffer {
                if !model.inStartupGrace {   // açılış nedeni (Finder komutu mu) bu süre dolunca belli olur
                    guard model.hasVisibleWindow(), !model.launchedByFinderCommand else { return notify(release) }
                    guard NSApp.isActive else { return }
                    if AppWindows.shared.isIdleForUpdate { return show(.offer(release)) }
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// Her sürüm için bir kez. İzin sorusu yanıtlanmadan uygulama kapanabilir; o zaman bildirim sonraki işte gönderilir
    /// ve izin en çok günde bir kez yeniden sorulur.
    private func notify(_ release: UpdateRelease) {
        guard notifyTask == nil, defaults.string(forKey: Key.notified) != release.version else { return }
        notifyTask = Task {
            defer { notifyTask = nil }
            let mayAsk = UpdateInfo.isDue(last: storedDate(Key.lastPermissionRequest))
            if mayAsk { defaults.set(Date().timeIntervalSince1970, forKey: Key.lastPermissionRequest) }
            guard await UpdateNotification.shared.isAllowed(mayAsk: mayAsk),
                  await UpdateNotification.shared.post(version: release.version) else { return }
            defaults.set(release.version, forKey: Key.notified)
        }
    }

    /// Bildirime tıklandı: MacRAR öne gelir ve güncelleme penceresi açılır.
    private func notificationClicked() {
        AppModel.shared.endQuickSessionTakeover()
        AppModel.shared.bringToFront()
        if let release = pendingRelease { show(.offer(release)) }
    }

    enum Outcome { case upToDate, newer(UpdateRelease), failed(String) }

    /// Aynı anda tek sorgu: süren denetim varken gelen istek onun sonucunu bekler.
    private func check() async -> Outcome {
        if let checkTask { return await checkTask.value }
        let task = Task { await fetch() }
        checkTask = task
        isChecking = true
        defer { checkTask = nil; isChecking = false }
        return await task.value
    }

    private func fetch() async -> Outcome {
        do {
            let release = try await Updater.fetchLatest()
            defaults.set(Date().timeIntervalSince1970, forKey: Key.lastCheck)
            guard UpdateInfo.isNewer(release.version, than: currentVersion) else {
                defaults.removeObject(forKey: Key.pending)
                return .upToDate
            }
            defaults.set(try? JSONEncoder().encode(release), forKey: Key.pending)
            return .newer(release)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Menü ve Ayarlar: sonuç her durumda söylenir.
    func checkFromMenu() {
        if case .working = phase { return UpdatePanel.shared.show(controller: self) }
        Task {
            switch await check() {
            case .newer(let release): show(.offer(release))
            case .upToDate:
                show(.message(title: String(localized: "MacRAR güncel."),
                              detail: String(localized: "Kullandığınız sürüm (\(currentVersion)) en son sürüm."), page: nil))
            case .failed(let message):
                show(.message(title: String(localized: "Güncellemeler denetlenemedi."), detail: message, page: nil))
            }
        }
    }

    /// Hakkında: sonuç pencerenin içinde yazar; yeni sürüm varsa true döner ve güncelleme penceresi açılır.
    func checkFromAbout() async -> Bool {
        aboutResult = nil
        switch await check() {
        case .newer(let release):
            show(.offer(release))
            return true
        case .upToDate:
            aboutResult = String(localized: "MacRAR güncel (\(currentVersion)).")
        case .failed(let message):
            aboutResult = String(localized: "Güncellemeler denetlenemedi.") + " " + message
        }
        return false
    }

    // MARK: Pencere

    private func show(_ next: Phase) {
        if case .working = phase { return }
        if case .offer = next {
            defaults.set(Date().timeIntervalSince1970, forKey: Key.lastOffer)
            UpdateNotification.shared.clear()
        }
        phase = next
        UpdatePanel.shared.show(controller: self)
    }

    func later() { close() }

    func skip(_ release: UpdateRelease) {
        defaults.set(release.version, forKey: Key.skipped)
        close()
    }

    func openPage(_ url: URL) {
        NSWorkspace.shared.open(url)
        close()
    }

    func close() {
        installTask?.cancel()
        phase = .idle
        UpdatePanel.shared.hide()
    }

    /// Kullanıcı pencereyi kapatma düğmesiyle kapattı.
    func panelClosed() {
        installTask?.cancel()
        phase = .idle
    }

    // MARK: Kurma

    func install(_ release: UpdateRelease) {
        guard AppWindows.shared.isIdleForUpdate else { return }
        phase = .working(String(localized: "Sürüm \(release.version) indiriliyor ve doğrulanıyor…"))
        installTask = Task { [weak self] in
            let app = Bundle.main.bundleURL
            do {
                let prepared = try await Updater.prepare(release, replacing: app, bundleID: Bundle.main.bundleIdentifier ?? "")
                defer { prepared.discard() }
                // İndirme sırasında yeni bir iş başladıysa bitmesi beklenir; değiştirme bu kontrolle aynı anda yapılır.
                if !AppWindows.shared.isIdleForUpdate {
                    self?.phase = .working(String(localized: "Süren işin bitmesi bekleniyor…"))
                    while !AppWindows.shared.isIdleForUpdate { try await Task.sleep(for: .milliseconds(300)) }
                }
                try Task.checkCancellation()
                let extensionWasOn = await AboutView.probeFinderExtension() == .enabled
                guard AppWindows.shared.isIdleForUpdate else { throw CancellationError() }
                try Updater.replace(appAt: app, with: prepared)
                prepared.discard()
                self?.relaunch(app: app, refreshingExtension: extensionWasOn)
            } catch {
                self?.installFailed(error, release: release)
            }
        }
    }

    private func installFailed(_ error: Error, release: UpdateRelease) {
        if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return close() }
        phase = .idle
        show(.message(title: String(localized: "Güncelleme kurulamadı."),
                      detail: error.localizedDescription + "\n\n" + String(localized: "İsterseniz yeni sürümü indirme sayfasından elle kurabilirsiniz."),
                      page: release.page))
    }

    /// Uygulama kapanınca yeni paketi sisteme tanıtan ve açan küçük bir kabuk işi bırakır, sonra kapanır.
    private func relaunch(app: URL, refreshingExtension: Bool) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", UpdateInfo.relaunchScript(processID: ProcessInfo.processInfo.processIdentifier),
                       app.path, refreshingExtension ? "1" : "0"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        UpdatePanel.shared.hide()
        NSApp.terminate(nil)
    }
}

/// Güncelleme penceresi; diğer bağımsız pencereler gibi (bkz. `SheetPanel`) ana pencereden ayrıdır.
@MainActor
final class UpdatePanel: NSObject, NSWindowDelegate {
    static let shared = UpdatePanel()
    private var panel: NSPanel?
    private weak var controller: UpdateController?

    func show(controller: UpdateController) {
        self.controller = controller
        if let panel, panel.isVisible { panel.makeKeyAndOrderFront(nil); return }
        let hosting = NSHostingController(rootView: UpdatePanelView(controller: controller, model: .shared))
        hosting.sizingOptions = [.preferredContentSize]
        let p = NSPanel(contentViewController: hosting)
        p.styleMask = [.titled, .closable]
        p.title = "MacRAR"
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        p.delegate = self
        p.center()
        panel = p
        p.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate()
    }

    func hide() {
        guard let panel else { return }
        panel.delegate = nil
        panel.orderOut(nil)
        self.panel = nil
    }

    func windowWillClose(_ notification: Notification) {
        panel = nil
        controller?.panelClosed()
    }
}

private struct UpdatePanelView: View {
    let controller: UpdateController
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch controller.phase {
            case .offer(let release): offer(release)
            case .working(let status): working(status)
            case .message(let title, let detail, let page): message(title, detail, page)
            case .idle: EmptyView()
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func offer(_ release: UpdateRelease) -> some View {
        Group {
            Text("MacRAR \(release.version) hazır").font(.headline)
            Text("Kullandığınız sürüm: \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"). Güncelleme indirilir, doğrulanır ve MacRAR yeniden açılır. Kayıtlı parolalar, ayarlar ve rar aracı yerinde kalır; macOS parolalar için izni yeniden sorabilir.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            let notes = controller.whatsNew(in: release)
            if !notes.isEmpty {
                ScrollView {
                    Text(notes).font(.callout).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                .frame(height: 170)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.1)))
            }
            let direct = controller.canInstallHere && release.archive != nil && release.checksum != nil
            if direct, !AppWindows.shared.isIdleForUpdate {
                Label("Süren iş ya da açık pencere bitince güncellenebilir.", systemImage: "hourglass")
                    .font(.callout).foregroundStyle(.orange)
            }
            HStack {
                Button("Bu Sürümü Atla") { controller.skip(release) }
                Spacer()
                Button("Sonra") { controller.later() }.keyboardShortcut(.cancelAction)
                if direct {
                    Button("Şimdi Güncelle") { controller.install(release) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!AppWindows.shared.isIdleForUpdate)
                } else {
                    Button("İndirme Sayfasını Aç") { controller.openPage(release.page) }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private func working(_ status: String) -> some View {
        Group {
            Text("MacRAR güncelleniyor").font(.headline)
            ProgressView().progressViewStyle(.linear)
            Text(status).font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Vazgeç") { controller.close() }.keyboardShortcut(.cancelAction)
            }
        }
    }

    private func message(_ title: String, _ detail: String, _ page: URL?) -> some View {
        Group {
            Text(verbatim: title).font(.headline)
            Text(verbatim: detail).font(.callout).foregroundStyle(.secondary)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                if let page {
                    Button("İndirme Sayfasını Aç") { controller.openPage(page) }
                }
                Button("Tamam") { controller.close() }.keyboardShortcut(.defaultAction)
            }
        }
    }
}
