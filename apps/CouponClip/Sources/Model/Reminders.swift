import Foundation
import UserNotifications

/// Local notifications before a coupon expires. One pending request per coupon, keyed by its id.
enum Reminders {
    static let enabledKey = "remindersOn"
    static let daysKey = "reminderDays"
    static let hourKey = "reminderHour"

    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    static var daysBefore: Int { UserDefaults.standard.object(forKey: daysKey) as? Int ?? 3 }
    static var hour: Int { UserDefaults.standard.object(forKey: hourKey) as? Int ?? 9 }

    static func requestPermission() {
        guard enabled else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func cancel(_ coupon: Coupon) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [coupon.id.uuidString])
    }

    /// Replaces the coupon's reminder (or just removes it if the coupon is used, expired or undated).
    static func schedule(_ coupon: Coupon, now: Date = .now) {
        cancel(coupon)
        guard enabled, coupon.isActive, let expires = coupon.expires else { return }
        let cal = Calendar.current
        let expiryDay = cal.startOfDay(for: expires)
        let options = [cal.date(byAdding: .day, value: -daysBefore, to: expiryDay), expiryDay].compactMap { $0 }
        for reminderDay in options {
            guard let fire = cal.date(bySettingHour: hour, minute: 0, second: 0, of: reminderDay), fire > now else {
                continue
            }
            let daysLeft = cal.dateComponents([.day], from: reminderDay, to: expiryDay).day ?? 0
            let content = UNMutableNotificationContent()
            content.title = switch daysLeft {
            case 0: "Coupon expires today"
            case 1: "Coupon expires tomorrow"
            default: "Coupon expires in \(daysLeft) days"
            }
            content.body = [coupon.displayStore, coupon.value, coupon.title]
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
            content.sound = .default
            let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            let request = UNNotificationRequest(identifier: coupon.id.uuidString, content: content,
                                                trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false))
            UNUserNotificationCenter.current().add(request) { _ in }
            return
        }
    }

    static func rescheduleAll(_ coupons: [Coupon]) {
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        for coupon in coupons { schedule(coupon) }
    }
}
