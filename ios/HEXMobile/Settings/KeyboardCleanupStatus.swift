import SwiftUI

/// The status is written by another process. Refresh only while this row is on screen.
struct KeyboardCleanupStatus: View {
    @State private var testing = false
    @FocusState private var focused: Bool

    var body: some View {
        if CleanupTaggerSettings().isEnabled {
            CleanupV3ModelStatus(download: CleanupV3Download.shared)
        }
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            if let line {
                Text(line)
                    .font(.footnote)
                    .foregroundStyle(HexTheme.textMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                    .accessibilityIdentifier("keyboard-full-cleanup-status")
            }
            if CleanupTaggerSettings().isEnabled && KeyboardCleanupModel.current?.isReady == true {
                if testing {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Switch to Hex Lab Keyboard with Full Access to run the sample. No need to speak or type.")
                            .font(.footnote)
                        TextField("Select Hex Lab Keyboard", text: .constant(""))
                            .textFieldStyle(.roundedBorder)
                            .focused($focused)
                        Button("Cancel") { testing = false }
                    }
                    .font(.subheadline)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                    .task {
                        focused = true
                        while CleanupTaggerSettings().sampleRequest != nil && !Task.isCancelled {
                            try? await Task.sleep(for: .milliseconds(250))
                        }
                        if !Task.isCancelled { testing = false }
                    }
                    .onDisappear { CleanupTaggerSettings().sampleRequest = nil }
                } else {
                    Button("Test in keyboard with sample text") {
                        CleanupTaggerSettings().sampleRequest = Date()
                        testing = true
                    }
                    .font(.subheadline.weight(.medium))
                    .buttonStyle(MultilingualStatusButtonStyle())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                    .accessibilityIdentifier("test-keyboard-full-cleanup")
                }
            }
        }
    }

    private var line: String? {
        let settings = CleanupTaggerSettings()
        guard settings.isEnabled else {
            return String(localized: "Turn on Clean up what I say in Dictation to use this.")
        }
        guard CleanupV3Download.shared.isInstalled else { return nil }
        let report = settings.keyboardReport
        if report?.outcome == .preparationFailed {
            return String(localized: "Couldn’t prepare the model. Check free storage and turn this switch off and on to retry.")
        }
        guard KeyboardCleanupModel.current?.isReady == true else {
            return String(localized: "Preparing the model for the keyboard…")
        }
        guard let report else {
            return String(localized: "Ready. Try an English dictation in the keyboard with a style other than Verbatim.")
        }
        switch report.outcome {
        case .used:
            if report.sample {
                return String(localized: "Sample passed in the keyboard (\(report.milliseconds) ms, \(report.freeMB) MB free before cleanup).")
            }
            return String(localized: "Last English keyboard cleanup used the full model (\(report.milliseconds) ms).")
        case .lowMemory: return String(localized: "Last time the keyboard used basic formatting because memory was low (\(report.freeMB) MB free).")
        case .busy: return String(localized: "Last time another model was busy, so the keyboard used basic formatting.")
        case .interrupted: return String(localized: "Paused after two interrupted attempts. Turn this switch off and on to retry.")
        case .timeout: return String(localized: "Last time cleanup took too long, so the keyboard used basic formatting.")
        case .unavailable, .failed, .preparationFailed:
            return String(localized: "Last time the model was unavailable, so the keyboard used basic formatting.")
        }
    }
}
