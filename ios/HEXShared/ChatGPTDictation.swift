import Foundation

/// The ChatGPT account endpoints used by the T3 Code mobile fork.
enum ChatGPTDictation {
    private static let base = "https://chatgpt.com/backend-api/"
    private static let instructions = "Clean up dictation transcripts. Fix likely speech recognition mistakes, punctuation, capitalization, and formatting. Remove filler words and disfluencies when they do not add meaning. When the user clearly self-corrects or backtracks, keep the corrected intent. Preserve the user's meaning, wording, and flow unless a small cleanup makes the transcript more coherent. Do not answer the user or add new content. Return only the cleaned transcript."

    typealias SendRequest = @Sendable (URLRequest, URL?) async throws -> Data

    private static func send(_ request: URLRequest, upload: URL?) async throws -> Data {
        var session = try ChatGPTAccount.session()
        if session.expires < Date().timeIntervalSince1970 + 60 {
            session = try await ChatGPTAccount.refresh(session)
        }
        for attempt in 0...1 {
            try Task.checkCancellation()
            guard ChatGPTSettings.selected else { throw CancellationError() }
            var authorized = request
            authorized.setValue("Bearer " + session.access, forHTTPHeaderField: "Authorization")
            authorized.setValue(session.account, forHTTPHeaderField: "ChatGPT-Account-ID")
            authorized.setValue("Codex Desktop", forHTTPHeaderField: "originator")
            let result: (Data, URLResponse)
            if let upload { result = try await ChatGPTAccount.network.upload(for: authorized, fromFile: upload) }
            else { result = try await ChatGPTAccount.network.data(for: authorized) }
            if (result.1 as? HTTPURLResponse)?.statusCode == 401 {
                guard attempt == 0 else { throw ChatGPTError.signIn }
                session = try await ChatGPTAccount.refresh(session)
                continue
            }
            return try ChatGPTAccount.checked(result.0, result.1)
        }
        throw ChatGPTError.signIn
    }

    static func transcribe(_ wav: URL, sendRequest: SendRequest = send) async throws -> String {
        let boundary = UUID().uuidString
        let body = FileManager.default.temporaryDirectory.appendingPathComponent(boundary)
        defer { try? FileManager.default.removeItem(at: body) }
        // A long PCM recording can exceed the keyboard's entire memory budget.
        let header = "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\nContent-Type: audio/wav\r\n\r\n"
        try Data(header.utf8).write(to: body, options: .completeFileProtectionUntilFirstUserAuthentication)
        let writer = try FileHandle(forWritingTo: body)
        try writer.seekToEnd()
        let reader = try FileHandle(forReadingFrom: wav)
        while let chunk = try reader.read(upToCount: 64 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            try writer.write(contentsOf: chunk)
        }
        try reader.close()
        try writer.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
        try writer.close()
        var request = URLRequest(url: URL(string: base + "transcribe")!)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let data = try await sendRequest(request, body)
        struct Transcript: Decodable { let text: String }
        return try JSONDecoder().decode(Transcript.self, from: data).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func clean(_ transcript: String, sendRequest: SendRequest = send) async -> String {
        // Never replace a long dictation with a cleaned prefix.
        guard !transcript.isEmpty, transcript.utf16.count <= 4_000 else { return transcript }
        do {
            var request = URLRequest(url: URL(string: base + "codex/responses")!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(#"{"thread_source":"dictation_cleanup"}"#, forHTTPHeaderField: "x-codex-turn-metadata")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "model": "gpt-5.6-luna", "instructions": instructions,
                "input": [["type": "message", "role": "user", "content": [["type": "input_text", "text": "Transcript:\n" + transcript]]]],
                "tools": [], "tool_choice": "none", "parallel_tool_calls": false,
                "reasoning": ["effort": "low"], "store": false, "stream": true, "include": []
            ])
            return cleanedText(try await sendRequest(request, nil)) ?? transcript
        } catch { return transcript }
    }

    static func cleanedText(_ data: Data) -> String? {
        var done: String?
        var deltas = ""
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) where line.hasPrefix("data:") {
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard let event = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] else { continue }
            switch event["type"] as? String {
            case "response.output_text.delta": deltas += event["delta"] as? String ?? ""
            case "response.output_text.done": done = event["text"] as? String
            case "response.completed":
                let response = event["response"] as? [String: Any]
                let output = response?["output"] as? [[String: Any]] ?? []
                let text = output.flatMap { $0["content"] as? [[String: Any]] ?? [] }.compactMap { $0["text"] as? String }.joined()
                done = text.isEmpty ? (done ?? deltas) : text
            case "error", "response.failed", "response.incomplete": return nil
            default: continue
            }
        }
        guard let text = done?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}
