import SwiftData
import SwiftUI

struct SettingsView: View {
    @AppStorage(Reminders.enabledKey) private var remindersOn = true
    @AppStorage(Reminders.daysKey) private var reminderDays = 3
    @AppStorage(Reminders.hourKey) private var reminderHour = 9
    @Query private var coupons: [Coupon]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Expiry reminders", isOn: $remindersOn)
                    if remindersOn {
                        Stepper(value: $reminderDays, in: 0...14) {
                            Text(reminderDays == 0 ? "On the day it expires"
                                 : "\(reminderDays) day\(reminderDays == 1 ? "" : "s") before")
                        }
                        Picker("Time", selection: $reminderHour) {
                            ForEach(6..<22, id: \.self) { hour in
                                Text(hourLabel(hour)).tag(hour)
                            }
                        }
                    }
                } footer: {
                    Text("A notification for each active coupon with an expiry date. If the reminder day has passed, you're reminded on the morning it expires.")
                }

                Section("About") {
                    LabeledContent("Coupons saved", value: "\(coupons.count)")
                    LabeledContent("Version", value: version)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onDisappear {
            if remindersOn { Reminders.requestPermission() }
            Reminders.rescheduleAll(coupons)
        }
    }

    private func hourLabel(_ hour: Int) -> String {
        let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: .now) ?? .now
        return date.formatted(date: .omitted, time: .shortened)
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        let b = info?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }
}
