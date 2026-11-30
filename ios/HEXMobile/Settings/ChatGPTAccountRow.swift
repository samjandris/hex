import SwiftUI

struct ChatGPTAccountRow: View {
    @Environment(\.openURL) private var openURL
    @State private var signedIn = (try? ChatGPTAccount.session()) != nil
    @State private var signingIn = false
    @State private var code: String?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if signedIn {
                Button("Sign out of ChatGPT") {
                    Task {
                        do {
                            try await ChatGPTAccount.signOut()
                            signedIn = false
                        } catch { self.error = error.localizedDescription }
                    }
                }
            } else if let code {
                Text(code).font(.headline.monospaced()).textSelection(.enabled)
                Button("Copy code and open ChatGPT") {
                    UIPasteboard.general.string = code
                    openURL(URL(string: "https://auth.openai.com/codex/device")!)
                }
                Button("Cancel") { signingIn = false }
            } else if signingIn {
                ProgressView()
            } else {
                Button("Sign in to ChatGPT") { signingIn = true }
            }
            if let error { Text(error).font(.footnote) }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .task(id: signingIn) {
            guard signingIn else { code = nil; return }
            error = nil
            do {
                let login = try await ChatGPTAccount.begin()
                try Task.checkCancellation()
                code = login.code
                try await ChatGPTAccount.complete(login)
                signedIn = true
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            signingIn = false
        }
    }
}
