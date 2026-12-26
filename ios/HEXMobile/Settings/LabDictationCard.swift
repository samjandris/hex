import SwiftUI

/// This is a readout, not a second set of model preferences. The last local
/// dictation is evidence of what ran, even if a download or setting changed.
struct LabDictationCard: View {
    let dictation: DictationController
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                let speech = speechEngine
                let cleanup = cleanupMode
                VStack(alignment: .leading, spacing: 8) {
                    SettingsSectionHeader(title: "Keyboard dictation")
                    SettingsCard {
                        row("Voice", icon: "waveform", value: speech.displayName)
                        SettingsDivider(leading: 16 + iconWidth + 12)
                        row("Cleanup", icon: "wand.and.stars", value: cleanup.label)

                        if let last = CleanupTaggerSettings().keyboardReport {
                            let matches = last.engine == speech && last.outcome == cleanup
                            SettingsDivider(leading: 16 + iconWidth + 12)
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Image(systemName: matches ? "checkmark.circle" : "clock")
                                    .frame(width: iconWidth)
                                if matches {
                                    Text("Used for your last keyboard dictation")
                                } else {
                                    Text("Last used · \(last.engine.displayName) + \(last.outcome.label)")
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .font(.footnote)
                .foregroundStyle(HexTheme.textMuted)
            }

            SettingsCard {
                NavigationLink(value: HomeRoute.settings(.advanced)) {
                    SettingsLinkLabel(title: SettingsPage.advanced.title, icon: SettingsPage.advanced.icon)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func row(_ title: LocalizedStringKey, icon: String, value: String) -> some View {
        SettingsAdaptiveRow {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: iconWidth)
                Text(title)
            }
        } control: {
            Text(value).fontWeight(.medium).foregroundStyle(HexTheme.textBase)
        }
        .font(.body)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(minHeight: 54)
        .accessibilityElement(children: .combine)
    }

    private var speechEngine: DictationEngine {
        if dictation.keyboardSessionEnabled { return dictation.engine }
        if CohereNanoSettings().isEnabled, KeyboardParakeetSettings().isEnabled,
           CohereNanoModelStore.isKeyboardEligible(), CohereNanoSettings.resolvedLanguage() != nil,
           CohereNanoDownload.shared.isInstalled {
            return .cohereNano
        }
        switch KeyboardParakeetPlan.current().modelChoice?.model {
        case .parakeetV2: return .parakeetV2
        case .parakeetUltra: return .parakeetUltra
        case nil: return .appleSpeech
        }
    }

    private var cleanupMode: KeyboardCleanupReport.Outcome {
        guard dictation.style != .verbatim else { return .verbatim }
        guard CleanupTaggerSettings().isEnabled else { return .off }
        let language = LanguageSettings().effectiveDictationLanguage ?? dictation.transcriptionLanguageID
        guard SpeechLanguagePicker.isEnglish(language) else { return .basic }
        let ready = dictation.keyboardSessionEnabled
            ? CleanupV3Download.shared.isInstalled
            : KeyboardCleanupModel.current?.isReady == true
        return ready ? .used : .unavailable
    }
}

private extension KeyboardCleanupReport.Outcome {
    var label: String {
        switch self {
        case .used: String(localized: "Hex Cleanup v3.1")
        case .verbatim: String(localized: "Off (Verbatim)")
        case .off: String(localized: "Off")
        case .basic: String(localized: "Basic formatting")
        case .lowMemory: String(localized: "Basic formatting (low memory)")
        case .busy: String(localized: "Basic formatting (model busy)")
        case .interrupted: String(localized: "Basic formatting (cleanup paused)")
        case .unavailable, .failed: String(localized: "Basic formatting (model unavailable)")
        }
    }
}
