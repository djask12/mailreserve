// ScheduleView.swift — the Schedule tab: automatic backups on or off, daily around an hour or every
// few hours, when the next one runs, a warning if notifications are off, and Open at Login. Every
// change is saved straight away.

import MailReserveKit
import SwiftUI

struct ScheduleView: View {
    @State private var model: ScheduleModel

    init(environment: AppEnvironment, onChange: @escaping @MainActor () -> Void) {
        _model = State(initialValue: ScheduleModel(environment: environment, onChange: onChange))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Back up automatically", isOn: saving(\.isEnabled))
                .accessibilityIdentifier("schedule.enabled")

            Group {
                Picker("When:", selection: saving(\.kind)) {
                    Text("Daily").tag(BackupSchedule.Kind.daily)
                    Text("Every few hours").tag(BackupSchedule.Kind.interval)
                }
                .pickerStyle(.radioGroup)
                .accessibilityIdentifier("schedule.kind")

                if model.kind == .daily {
                    Picker("Around:", selection: saving(\.hour)) {
                        ForEach(0..<24, id: \.self) { hour in
                            Text(String(format: "%02d:00", hour)).tag(hour)
                        }
                    }
                    .fixedSize()
                    .accessibilityIdentifier("schedule.hour")
                } else {
                    Stepper(model.everyHours == 1 ? "Every hour" : "Every \(model.everyHours) hours", value: saving(\.everyHours), in: 1...24)
                        .accessibilityIdentifier("schedule.everyHours")
                }
            }
            .disabled(!model.isEnabled)
            .padding(.leading, 20)

            Text(model.nextText)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("schedule.next")

            Text("If your Mac is asleep or off at that time, the backup runs soon after it wakes. If the backup folder isn't available (a drive or NAS share that isn't connected), MailReserve checks again every 15 minutes and backs up once it's back. If it still can't an hour later, or a backup fails, you get a notification.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let note = model.notificationsNote {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("schedule.notificationsNote")
                Button("Open Notification Settings...") { model.openNotificationSettings() }
            }

            Divider()

            Toggle("Open MailReserve at login", isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) }))
                .accessibilityIdentifier("schedule.openAtLogin")
            if let note = model.loginItemNote {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(model.loginItem == .off ? Color.secondary : Color.orange)
                    .accessibilityIdentifier("schedule.loginItemNote")
            }
            if model.loginItem == .needsApproval {
                Button("Open Login Items Settings...") { model.openLoginItemsSettings() }
            }

            if let error = model.error {
                Text(error).foregroundStyle(.red)
            }
            Spacer(minLength: 0)
        }
        .padding()
        .task {
            model.load()
            await model.loadNotificationPermission()
        }
    }

    /// A binding to one of the model's settings that saves the schedule whenever it changes.
    private func saving<Value>(_ keyPath: ReferenceWritableKeyPath<ScheduleModel, Value>) -> Binding<Value> {
        Binding(
            get: { model[keyPath: keyPath] },
            set: { newValue in
                model[keyPath: keyPath] = newValue
                model.save()
            }
        )
    }
}
