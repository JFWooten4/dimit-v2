import SwiftUI

/// ARCHITECTURE.md §10: "Displays (per-display list with backend name and
/// DDC experimental toggle)." The DDC toggle itself is out of scope for
/// C4, so that cycle shipped the per-display list and real backend names
/// only. C5b added the Experimental DDC toggle below, completing the spec
/// line.
struct DisplaysSettingsTab: View {
    @ObservedObject var appState: AppState
    @ObservedObject var displayManager: DisplayManager
    @ObservedObject var pwmSafeCoordinator: PWMSafeCoordinator
    var backlightSession: BacklightSession? = nil
    var onConfirmationChanged: (Bool) -> Void = { _ in }

    var body: some View {
        Form {
            Section {
                ForEach(displayManager.displays) { display in
                    DisplayRow(appState: appState, display: display, backendName: pwmSafeCoordinator.backendName(for: display))
                }
            }

            if let backlightSession {
                Section {
                    Toggle("backlight.title", isOn: $appState.backlightOffAtZero)
                    if appState.backlightOffAtZero {
                        Text("backlight.qualification_help")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    BacklightDisplayOptions(
                        session: backlightSession,
                        displays: appState.backlightOffAtZero ? displayManager.displays : [],
                        onConfirmationChanged: onConfirmationChanged
                    )
                }
            }

            // C5b/CLAUDE.md §3.4: "Ships in 1.0 as an Experimental toggle
            // in Settings (`Config.ddcEnabled`, default OFF); promoted to
            // default ON in 1.1 after a second monitor and beta feedback."
            Section {
                Toggle(isOn: $appState.ddcEnabled) {
                    Text("settings.ddc_experimental")
                }
                Text("settings.ddc_help")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("settings.ddc_single_display_only")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }
}

private struct BacklightDisplayOptions: View {
    @ObservedObject var session: BacklightSession
    let displays: [DisplayInfo]
    let onConfirmationChanged: (Bool) -> Void
    @State private var confirming: (DisplayInfo, BacklightHardware.Qualification)?

    var body: some View {
        ForEach(displays) { display in
            HStack {
                Text(display.name)
                Spacer()
                if session.isConfirmed(display) {
                    Button("backlight.clear_confirmation") { session.setConfirmed(display, approval: nil) }
                        .disabled(session.isBusy)
                } else {
                    let qualifications = session.availableQualifications(for: display)
                    if qualifications.isEmpty {
                        Text("backlight.unsupported_label")
                            .foregroundStyle(.secondary)
                    } else {
                        Menu("backlight.confirm") {
                            ForEach(qualifications, id: \.method) { approval in
                                Button(approval.method == .native ? "backlight.native" : "backlight.ddc_standby") {
                                    confirming = (display, approval)
                                }
                            }
                        }
                        .disabled(session.isBusy)
                    }
                }
            }
        }
        .onChange(of: confirming != nil, perform: onConfirmationChanged)
        .onDisappear { onConfirmationChanged(false) }
        .confirmationDialog("backlight.confirm_title", isPresented: Binding(
            get: { confirming != nil },
            set: { if !$0 { confirming = nil } }
        ), presenting: confirming) { display, approval in
            Button("backlight.confirm_button") { session.setConfirmed(display, approval: approval) }
        } message: { _, approval in
            Text(approval.method == .native ? "backlight.confirm_native_help" : "backlight.confirm_help")
        }

        if !session.pendingNames.isEmpty {
            Text("backlight.pending_status")
            Text(session.pendingNames.joined(separator: ", "))
            Button("backlight.retry") { session.requestRestore() }
        }
    }
}

private struct DisplayRow: View {
    @ObservedObject var appState: AppState
    let display: DisplayInfo
    let backendName: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(display.name).bold()
                if display.isBuiltin {
                    Tag(text: "settings.display_builtin")
                }
                if display.isAppleDisplay {
                    Tag(text: "settings.display_apple")
                }
            }
            Text(backendLine)
                .font(.caption)
                .foregroundStyle(backendName == nil ? .orange : .secondary)
        }
        .padding(.vertical, 2)
    }

    private var backendLine: String {
        guard let backendName else {
            return appState.localized("settings.display_no_backend")
        }
        return appState.localized("settings.display_backend", backendName)
    }
}

private struct Tag: View {
    let text: LocalizedStringResource

    var body: some View {
        Text(text)
            .font(.caption2.bold())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.secondary.opacity(0.15), in: Capsule())
    }
}
