import XCTest
@testable import HEX

final class ChatGPTDictationTests: XCTestCase {
    func testRecordingPostsMultipartWAVToChatGPT() async throws {
        let clip = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: clip) }
        let samples = Data([0, 255, 1, 254])
        try samples.write(to: clip)
        let transcript = try await ChatGPTDictation.transcribe(clip) { request, file in
            XCTAssertEqual(request.url?.absoluteString, "https://chatgpt.com/backend-api/transcribe")
            XCTAssertEqual(request.httpMethod, "POST")
            let body = try Data(contentsOf: XCTUnwrap(file))
            XCTAssertNotNil(body.range(of: Data("filename=\"dictation.wav\"".utf8)))
            XCTAssertNotNil(body.range(of: samples))
            return Data(#"{"text":"  raw words  "}"#.utf8)
        }
        XCTAssertEqual(transcript, "raw words")
    }

    func testCleanupUsesSeparateRequestAndKeepsRawTextOnFailure() async {
        let result = await ChatGPTDictation.clean("no wait Tuesday") { request, file in
            XCTAssertNil(file)
            XCTAssertEqual(request.url?.path, "/backend-api/codex/responses")
            let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any]
            XCTAssertEqual(body?["tool_choice"] as? String, "none")
            XCTAssertEqual(body?["stream"] as? Bool, true)
            throw ChatGPTError.http(503)
        }
        XCTAssertEqual(result, "no wait Tuesday")
        let long = String(repeating: "word ", count: 801)
        let kept = await ChatGPTDictation.clean(long) { _, _ in
            XCTFail("Long dictation should stay intact")
            return Data()
        }
        XCTAssertEqual(kept, long)
    }

    func testCleanupRequiresCompleteText() {
        let delta = #"data: {"type":"response.output_text.delta","delta":"only part"}"#
        XCTAssertNil(ChatGPTDictation.cleanedText(Data(delta.utf8)))
        let done = #"data: {"type":"response.output_text.done","text":"The whole transcript."}"#
        let stream = delta + "\r\n\r\n" + done
        XCTAssertEqual(ChatGPTDictation.cleanedText(Data(stream.utf8)), "The whole transcript.")
        XCTAssertNil(ChatGPTDictation.cleanedText(Data((stream + "\n" + #"data: {"type":"response.failed"}"#).utf8)))
    }

    func testCleanupReadsCompletedResponseWithoutDeltas() {
        let stream = #"data: {"type":"response.completed","response":{"output":[{"content":[{"text":"One."}]}]}}"#
        XCTAssertEqual(ChatGPTDictation.cleanedText(Data(stream.utf8)), "One.")
    }

    func testOlderInterruptedRecordingStaysOnDevice() throws {
        let record = #"{"jobID":"previous","fileName":"clip.wav","seconds":2,"cutShort":true,"at":0}"#
        XCTAssertNil(try JSONDecoder().decode(KeyboardInterruptedRecording.self, from: Data(record.utf8)).chatGPT)
    }

    func testRefreshPreservesAccountAndRefreshTokenWhenOmitted() throws {
        let jwt = "header." + Data(#"{"https://api.openai.com/auth":{"chatgpt_account_id":"test-account"},"exp":3600}"#.utf8)
            .base64EncodedString() + ".signature"
        let original = try ChatGPTSession(tokens: JSONEncoder().encode(["access_token": jwt, "refresh_token": "first"]))
        let renewed = try ChatGPTSession(tokens: JSONEncoder().encode(["access_token": jwt]), previous: original)
        XCTAssertEqual(renewed.account, "test-account")
        XCTAssertEqual(renewed.refresh, original.refresh)
        XCTAssertEqual(renewed.expires, 3600)
        XCTAssertNotEqual(renewed.revision, original.revision)
    }
}
