import AppKit
import UserNotifications
import MacRARCore

/// Yeni sürümü macOS bildirimiyle haber verir: MacRAR'ı yalnızca Finder'ın sağ tık menüsünden kullanan biri güncelleme
/// penceresini hiç görmez. İzin ancak gerçekten yeni bir sürüm bulununca istenir.
@MainActor
final class UpdateNotification: NSObject, UNUserNotificationCenterDelegate {
    static let shared = UpdateNotification()
    private static let identifier = "update"

    private var center: UNUserNotificationCenter { .current() }   // yalnızca .app paketi içinde kullanılabilir
    private var onClick: () -> Void = {}

    /// Açılış bitmeden çağrılmalı: uygulamayı bildirime tıklamak başlattıysa tıklama da buraya gelir.
    func activate(onClick: @escaping () -> Void) {
        self.onClick = onClick
        center.delegate = self
    }

    /// Henüz karar verilmediyse izin sorulur. Verilmediyse ya da daha önce reddedildiyse false.
    func isAllowed(mayAsk: Bool) async -> Bool {
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional: return true
        case .notDetermined where mayAsk: return (try? await center.requestAuthorization(options: [.alert])) ?? false
        default: return false
        }
    }

    /// Bildirim sisteme teslim edildiyse true.
    func post(version: String) async -> Bool {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "MacRAR \(version) hazır")
        content.body = String(localized: "Yenilikleri görmek ve güncellemek için tıklayın.")
        do {
            try await center.add(UNNotificationRequest(identifier: Self.identifier, content: content, trigger: nil))
            return true
        } catch {
            NSLog("MacRAR: güncelleme bildirimi gönderilemedi: \(error.localizedDescription)")
            return false
        }
    }

    func clear() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        center.removeDeliveredNotifications(withIdentifiers: [Self.identifier])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        await MainActor.run { onClick() }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .list] }
}
