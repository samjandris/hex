import SwiftUI

/// The app prepares the model. The keyboard reports only the speech engine and cleanup outcome.
struct KeyboardCleanupStatus: View {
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
        guard let report, let engine = report.engine?.displayName else {
            return String(localized: "Ready for English keyboard dictation in any style except Verbatim.")
        }
        switch report.outcome {
        case .used:
            return String(localized: "Last English dictation used \(engine) and full cleanup.")
        case .lowMemory:
            return String(localized: "Last English dictation used \(engine) and basic formatting because memory was low.")
        case .busy:
            return String(localized: "Last English dictation used \(engine) and basic formatting while another model was busy.")
        case .interrupted:
            return String(localized: "Paused after two interrupted attempts. Turn this switch off and on to retry.")
        case .unavailable, .failed, .preparationFailed:
            return String(localized: "Last English dictation used \(engine) and basic formatting because cleanup was unavailable.")
        }
    }
}
