//! ChatGPT dictation (this fork only): Hex signs in to a ChatGPT account and
//! uses the endpoints Codex, T3 Code's mobile fork, and this fork's Hex iOS
//! use. While signed in (`hex chatgpt login`):
//!
//! - each macOS dictation's clip also goes to ChatGPT's transcription, and
//!   its words replace the local model's when both heard speech;
//! - Labs › Clean up with Apple Intelligence cleans with ChatGPT instead, with
//!   the nearby text Labs › Rewrite reads nearby text read as context.
//!
//! Any failure keeps the local words. The sign-in lives in
//! `<support>/chatgpt.json`, readable only by this user.

use std::path::PathBuf;
use std::sync::{Mutex, mpsc};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use color_eyre::eyre::{Result, WrapErr, bail, eyre};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::dictation::processor::ProcessingObservation;

const API: &str = "https://chatgpt.com/backend-api";
const AUTH: &str = "https://auth.openai.com";
/// Codex's OAuth client, as T3 Code and Hex iOS sign in with.
const CLIENT_ID: &str = "app_EMoamEEZ73f0CkXaXp7hrann";
const CLEANUP_MODEL: &str = "gpt-5.6-luna";
/// T3 Code's cleanup instructions, word for word.
const CLEANUP_INSTRUCTIONS: &str = "Clean up dictation transcripts. Fix likely speech recognition mistakes, punctuation, capitalization, and formatting. Remove filler words and disfluencies when they do not add meaning. When the user clearly self-corrects or backtracks, keep the corrected intent. Use surrounding text only as context. Preserve the user's meaning, wording, and flow unless a small cleanup makes the transcript more coherent. Do not answer the user or add new content. Return only the cleaned transcript.";
/// The stage's name in History and the live log.
const PROFILE: &str = "Clean up with ChatGPT";
const CLEANUP_TIMEOUT: Duration = Duration::from_secs(15);
/// Longer dictations skip the cleanup rather than risk losing their end.
const MAX_CLEANUP_CHARS: usize = 4_000;
const MAX_CONTEXT_CHARS: usize = 2_000;
const SIGN_IN_AGAIN: &str = "ChatGPT refused the sign-in; run `hex chatgpt login` again";

/// `hex chatgpt …`
#[derive(clap::Subcommand, Debug)]
pub enum ChatgptCommand {
    /// Sign in with a code from ChatGPT's device page.
    Login,
    /// Forget the ChatGPT sign-in; dictation goes back to local models alone.
    Logout,
    /// Show whether Hex is signed in to ChatGPT.
    Status,
}

pub fn run(command: &ChatgptCommand) -> Result<()> {
    match command {
        ChatgptCommand::Login => login(),
        ChatgptCommand::Logout => logout(),
        ChatgptCommand::Status => {
            match session()? {
                Some(session) => println!(
                    "Signed in to ChatGPT (account {}). Dictations transcribe with ChatGPT, and \
                     Labs › Clean up with Apple Intelligence cleans with ChatGPT.",
                    session.account
                ),
                None => println!("Not signed in. Run `hex chatgpt login`."),
            }
            Ok(())
        }
    }
}

/// Whether a ChatGPT sign-in is saved (read as each dictation starts its
/// transcription and its cleanup).
pub(crate) fn signed_in() -> bool {
    matches!(session(), Ok(Some(_)))
}

/// ChatGPT's transcription of one clip, running beside the local model's.
pub(crate) struct PendingTranscript {
    receiver: mpsc::Receiver<Result<String>>,
    started: Instant,
}

/// Sends `samples` (16 kHz mono) to ChatGPT in the background while signed
/// in.
pub(crate) fn start_transcription(samples: &[f32]) -> Option<PendingTranscript> {
    if samples.is_empty() || !signed_in() {
        return None;
    }
    let samples = samples.to_vec();
    let (sender, receiver) = mpsc::channel();
    std::thread::Builder::new()
        .name("chatgpt-transcribe".into())
        .spawn(move || {
            let _ = sender.send(transcribe(&samples));
        })
        .ok()?;
    Some(PendingTranscript {
        receiver,
        started: Instant::now(),
    })
}

impl PendingTranscript {
    /// ChatGPT's words, or `None` (logged) when the request failed.
    pub(crate) fn wait(self) -> Option<String> {
        let result = self
            .receiver
            .recv()
            .unwrap_or_else(|_| Err(eyre!("the ChatGPT request stopped")));
        let latency_ms = self.started.elapsed().as_millis() as u64;
        match result {
            Ok(text) => {
                tracing::info!(latency_ms, "transcribed dictation with ChatGPT");
                Some(text)
            }
            Err(error) => {
                tracing::warn!(
                    latency_ms,
                    error = format!("{error:#}"),
                    "ChatGPT transcription failed; using the local transcript"
                );
                None
            }
        }
    }
}

/// One ChatGPT pass in place of Apple Intelligence's. Whatever happens, the
/// dictation pastes: a failed, late, or runaway answer keeps `text`, with the
/// reason recorded.
pub(crate) fn cleanup_stage(
    text: &str,
    surrounding: &str,
) -> (String, Option<ProcessingObservation>) {
    if text.chars().count() > MAX_CLEANUP_CHARS {
        return (text.to_owned(), None);
    }
    let started = Instant::now();
    let result = clean(text, surrounding).and_then(|answer| {
        let cleaned = crate::dictation::apple_cleanup::tidy(&answer, text);
        // An answer or an essay is not a cleanup.
        if cleaned.chars().count() > text.chars().count() * 3 / 2 + 16 {
            bail!("the cleaned text is much longer than the transcript");
        }
        Ok(cleaned)
    });
    let latency_ms = started.elapsed().as_millis() as u64;
    let observation = |fallback| ProcessingObservation {
        profile: PROFILE.into(),
        latency_ms,
        model: Some(format!("chatgpt/{CLEANUP_MODEL}")),
        fallback,
    };
    match result {
        Ok(cleaned) => {
            tracing::info!(latency_ms, "dictation cleanup with ChatGPT completed");
            (cleaned, Some(observation(None)))
        }
        Err(error) => {
            let reason = format!("{error:#}");
            tracing::warn!(
                latency_ms,
                reason,
                "dictation cleanup with ChatGPT fell back to the corrected transcript"
            );
            (text.to_owned(), Some(observation(Some(reason))))
        }
    }
}

fn transcribe(samples: &[f32]) -> Result<String> {
    let boundary = format!("hex-{}", now_nanos());
    let mut body = format!(
        "--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; \
         filename=\"dictation.wav\"\r\nContent-Type: audio/wav\r\n\r\n"
    )
    .into_bytes();
    body.extend(wav(samples)?);
    body.extend(format!("\r\n--{boundary}--\r\n").into_bytes());
    let rate = crate::dictation::PARAKEET_SAMPLE_RATE as usize;
    let timeout = Duration::from_secs(20 + (samples.len() / rate / 2) as u64);
    let reply = send(
        &format!("{API}/transcribe"),
        &format!("multipart/form-data; boundary={boundary}"),
        &body,
        timeout,
        None,
    )?;
    #[derive(Deserialize)]
    struct Transcript {
        text: String,
    }
    let transcript: Transcript =
        serde_json::from_slice(&reply).wrap_err("ChatGPT returned an unreadable transcript")?;
    Ok(transcript.text.trim().to_owned())
}

fn wav(samples: &[f32]) -> Result<Vec<u8>> {
    let spec = hound::WavSpec {
        channels: 1,
        sample_rate: crate::dictation::PARAKEET_SAMPLE_RATE,
        bits_per_sample: 16,
        sample_format: hound::SampleFormat::Int,
    };
    let mut cursor = std::io::Cursor::new(Vec::with_capacity(44 + samples.len() * 2));
    let mut writer = hound::WavWriter::new(&mut cursor, spec)?;
    for sample in samples {
        writer.write_sample((sample.clamp(-1.0, 1.0) * f32::from(i16::MAX)) as i16)?;
    }
    writer.finalize()?;
    Ok(cursor.into_inner())
}

fn clean(transcript: &str, surrounding: &str) -> Result<String> {
    let context: String = surrounding.trim().chars().take(MAX_CONTEXT_CHARS).collect();
    let input = if context.is_empty() {
        format!("Transcript:\n{transcript}")
    } else {
        format!("Surrounding text:\n{context}\n\nTranscript:\n{transcript}")
    };
    let body = json!({
        "model": CLEANUP_MODEL,
        "instructions": CLEANUP_INSTRUCTIONS,
        "input": [{"type": "message", "role": "user", "content": [{"type": "input_text", "text": input}]}],
        "tools": [],
        "tool_choice": "none",
        "parallel_tool_calls": false,
        "reasoning": {"effort": "low"},
        "store": false,
        "stream": true,
        "include": [],
    });
    let reply = send(
        &format!("{API}/codex/responses"),
        "application/json",
        &serde_json::to_vec(&body)?,
        CLEANUP_TIMEOUT,
        Some(r#"{"thread_source":"dictation_cleanup"}"#),
    )?;
    cleaned_text(&reply).ok_or_else(|| eyre!("ChatGPT returned no cleaned text"))
}

/// The answer in a Responses event stream: the completed response's text,
/// else the last finished text, else the deltas. A failed response is none.
fn cleaned_text(stream: &[u8]) -> Option<String> {
    let mut done = None;
    let mut deltas = String::new();
    for line in String::from_utf8_lossy(stream).lines() {
        let Some(data) = line.strip_prefix("data:") else {
            continue;
        };
        let Ok(event) = serde_json::from_str::<Value>(data.trim()) else {
            continue;
        };
        match event["type"].as_str() {
            Some("response.output_text.delta") => {
                deltas.push_str(event["delta"].as_str().unwrap_or_default());
            }
            Some("response.output_text.done") => done = event["text"].as_str().map(str::to_owned),
            Some("response.completed") => {
                let text: String = event["response"]["output"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .flat_map(|item| item["content"].as_array().into_iter().flatten())
                    .filter_map(|content| content["text"].as_str())
                    .collect();
                if !text.is_empty() {
                    done = Some(text);
                }
            }
            Some("error" | "response.failed" | "response.incomplete") => return None,
            _ => {}
        }
    }
    let text = done.unwrap_or(deltas);
    let text = text.trim();
    (!text.is_empty()).then(|| text.to_owned())
}

// --- The sign-in ---------------------------------------------------------

/// Never `Debug`: the tokens must not reach a log.
#[derive(Clone, Serialize, Deserialize)]
struct Session {
    access: String,
    refresh: String,
    account: String,
    /// When `access` expires, in seconds since the Unix epoch.
    expires: u64,
}

impl Session {
    fn from_tokens(body: &[u8], previous: Option<&Session>) -> Result<Self> {
        #[derive(Deserialize)]
        struct Tokens {
            access_token: String,
            refresh_token: Option<String>,
            id_token: Option<String>,
        }
        let tokens: Tokens =
            serde_json::from_slice(body).wrap_err("ChatGPT returned unreadable tokens")?;
        let refresh = tokens
            .refresh_token
            .or_else(|| previous.map(|session| session.refresh.clone()))
            .filter(|refresh| !refresh.is_empty())
            .ok_or_else(|| eyre!("ChatGPT returned no refresh token"))?;
        let access = claims(&tokens.access_token);
        let id = tokens.id_token.as_deref().map(claims).unwrap_or_default();
        let account = [
            &id["chatgpt_account_id"],
            &access["chatgpt_account_id"],
            &access["https://api.openai.com/auth"]["chatgpt_account_id"],
        ]
        .into_iter()
        .find_map(|value| value.as_str().map(str::to_owned))
        .or_else(|| previous.map(|session| session.account.clone()))
        .ok_or_else(|| eyre!("ChatGPT returned no account"))?;
        Ok(Self {
            access: tokens.access_token,
            refresh,
            account,
            expires: access["exp"].as_u64().unwrap_or(0),
        })
    }
}

fn path() -> Result<PathBuf> {
    Ok(crate::app_paths::support_dir()?.join("chatgpt.json"))
}

fn session() -> Result<Option<Session>> {
    match std::fs::read(path()?) {
        Ok(bytes) => Ok(Some(
            serde_json::from_slice(&bytes).wrap_err("chatgpt.json is unreadable")?,
        )),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(error) => Err(error.into()),
    }
}

fn store(session: &Session) -> Result<()> {
    let path = path()?;
    if let Some(parent) = path.parent() {
        crate::app_paths::create_private_dir(parent)?;
    }
    let temporary = path.with_extension("json.tmp");
    let mut options = std::fs::OpenOptions::new();
    options.create(true).write(true).truncate(true);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
    std::io::Write::write_all(&mut options.open(&temporary)?, &serde_json::to_vec(session)?)?;
    std::fs::rename(&temporary, &path)?;
    Ok(())
}

/// Sends one request as the signed-in account, refreshing an expiring or
/// refused sign-in once.
fn send(
    url: &str,
    content_type: &str,
    body: &[u8],
    timeout: Duration,
    metadata: Option<&str>,
) -> Result<Vec<u8>> {
    let mut session =
        session()?.ok_or_else(|| eyre!("not signed in to ChatGPT; run `hex chatgpt login`"))?;
    if session.expires < now_secs() + 60 {
        session = refresh(&session)?;
    }
    let agent = crate::net::agent(url, |config| {
        config
            .timeout_global(Some(timeout))
            .http_status_as_error(true)
    });
    for attempt in 0..2 {
        let mut request = agent
            .post(url)
            .header("Authorization", &format!("Bearer {}", session.access))
            .header("ChatGPT-Account-ID", &session.account)
            .header("originator", "Codex Desktop")
            .header("Content-Type", content_type);
        if let Some(metadata) = metadata {
            request = request.header("x-codex-turn-metadata", metadata);
        }
        match request.send(body) {
            Ok(mut response) => return Ok(response.body_mut().read_to_vec()?),
            Err(ureq::Error::StatusCode(401)) if attempt == 0 => session = refresh(&session)?,
            Err(error) => bail!(crate::net::unreachable(url, &error)),
        }
    }
    bail!(SIGN_IN_AGAIN)
}

/// A fresh sign-in from `stale`'s refresh token, unless another request
/// already replaced it.
fn refresh(stale: &Session) -> Result<Session> {
    static REFRESH: Mutex<()> = Mutex::new(());
    let _one_at_a_time = REFRESH.lock().unwrap_or_else(|error| error.into_inner());
    let current = session()?.ok_or_else(|| eyre!(SIGN_IN_AGAIN))?;
    if current.refresh != stale.refresh {
        return Ok(current);
    }
    let tokens = auth_post(
        "/oauth/token",
        &json!({"grant_type": "refresh_token", "client_id": CLIENT_ID, "refresh_token": current.refresh}),
    )
    .map_err(|error| eyre!("{SIGN_IN_AGAIN} ({})", crate::net::reason(&error)))?;
    let fresh = Session::from_tokens(&tokens, Some(&current))?;
    store(&fresh)?;
    Ok(fresh)
}

fn auth_post(path: &str, body: &Value) -> std::result::Result<Vec<u8>, ureq::Error> {
    let url = format!("{AUTH}{path}");
    let agent = crate::net::agent(&url, |config| {
        config
            .timeout_global(Some(Duration::from_secs(30)))
            .http_status_as_error(true)
    });
    let mut response = agent
        .post(&url)
        .header("Content-Type", "application/json")
        .send(body.to_string().as_bytes())?;
    response.body_mut().read_to_vec()
}

fn login() -> Result<()> {
    let start: Value = serde_json::from_slice(
        &auth_post("/api/accounts/deviceauth/usercode", &json!({"client_id": CLIENT_ID}))
            .map_err(|error| eyre!(crate::net::unreachable(AUTH, &error)))?,
    )?;
    let id = start["device_auth_id"].as_str();
    let code = start["user_code"].as_str().or(start["usercode"].as_str());
    let (Some(id), Some(code)) = (id, code) else {
        bail!("ChatGPT returned an unreadable sign-in code");
    };
    let interval = start["interval"]
        .as_u64()
        .or_else(|| start["interval"].as_str().and_then(|text| text.parse().ok()))
        .unwrap_or(5)
        .clamp(1, 60);
    let page = format!("{AUTH}/codex/device");
    println!("Open {page} and enter this code: {code}");
    let _ = crate::desktop::opencode_catalog::open_url(&page);
    let deadline = Instant::now() + Duration::from_secs(15 * 60);
    while Instant::now() < deadline {
        std::thread::sleep(Duration::from_secs(interval));
        let reply = match auth_post(
            "/api/accounts/deviceauth/token",
            &json!({"device_auth_id": id, "user_code": code}),
        ) {
            Ok(reply) => reply,
            // Not approved yet.
            Err(ureq::Error::StatusCode(403 | 404)) => continue,
            Err(error) => bail!(crate::net::unreachable(AUTH, &error)),
        };
        let approved: Value = serde_json::from_slice(&reply)?;
        let (Some(authorization), Some(verifier)) = (
            approved["authorization_code"].as_str(),
            approved["code_verifier"].as_str(),
        ) else {
            bail!("ChatGPT returned an unreadable sign-in");
        };
        let form = url::form_urlencoded::Serializer::new(String::new())
            .append_pair("grant_type", "authorization_code")
            .append_pair("code", authorization)
            .append_pair("client_id", CLIENT_ID)
            .append_pair("redirect_uri", &format!("{AUTH}/deviceauth/callback"))
            .append_pair("code_verifier", verifier)
            .finish();
        let url = format!("{AUTH}/oauth/token");
        let tokens = crate::net::agent(&url, |config| config.http_status_as_error(true))
            .post(&url)
            .header("Content-Type", "application/x-www-form-urlencoded")
            .send(form.as_bytes())
            .and_then(|mut response| response.body_mut().read_to_vec())
            .map_err(|error| eyre!(crate::net::unreachable(&url, &error)))?;
        store(&Session::from_tokens(&tokens, None)?)?;
        println!("Signed in to ChatGPT. Hex uses it from the next dictation.");
        return Ok(());
    }
    bail!("the sign-in code expired; run `hex chatgpt login` again")
}

fn logout() -> Result<()> {
    let Some(session) = session()? else {
        println!("Not signed in.");
        return Ok(());
    };
    std::fs::remove_file(path()?)?;
    // Best effort: the sign-in is already gone from this computer.
    let _ = auth_post(
        "/oauth/revoke",
        &json!({"token": session.refresh, "token_type_hint": "refresh_token", "client_id": CLIENT_ID}),
    );
    println!("Signed out of ChatGPT.");
    Ok(())
}

/// The JSON payload of a JWT, or `Null`.
fn claims(jwt: &str) -> Value {
    jwt.split('.')
        .nth(1)
        .and_then(base64url)
        .and_then(|bytes| serde_json::from_slice(&bytes).ok())
        .unwrap_or_default()
}

fn base64url(text: &str) -> Option<Vec<u8>> {
    let mut out = Vec::with_capacity(text.len() * 3 / 4);
    let (mut bits, mut count) = (0u32, 0);
    for byte in text.bytes() {
        let value = match byte {
            b'A'..=b'Z' => byte - b'A',
            b'a'..=b'z' => byte - b'a' + 26,
            b'0'..=b'9' => byte - b'0' + 52,
            b'-' | b'+' => 62,
            b'_' | b'/' => 63,
            b'=' => break,
            _ => return None,
        };
        bits = (bits << 6) | u32::from(value);
        count += 6;
        if count >= 8 {
            count -= 8;
            out.push((bits >> count) as u8);
            bits &= (1 << count) - 1;
        }
    }
    Some(out)
}

fn now_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |since| since.as_secs())
}

fn now_nanos() -> u128 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |since| since.as_nanos())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn jwt(payload: &Value) -> String {
        const TABLE: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
        let bytes = serde_json::to_vec(payload).unwrap();
        let mut encoded = String::new();
        for chunk in bytes.chunks(3) {
            let n = u32::from_be_bytes([
                0,
                chunk[0],
                *chunk.get(1).unwrap_or(&0),
                *chunk.get(2).unwrap_or(&0),
            ]);
            for (index, shift) in [18, 12, 6, 0].into_iter().enumerate() {
                if index <= chunk.len() {
                    encoded.push(char::from(TABLE[((n >> shift) & 63) as usize]));
                }
            }
        }
        format!("header.{encoded}.signature")
    }

    #[test]
    fn a_sign_in_reads_its_account_and_expiry_from_the_tokens() {
        let access = jwt(&json!({
            "exp": 1_900_000_000u64,
            "https://api.openai.com/auth": {"chatgpt_account_id": "account-1"},
        }));
        let body = json!({"access_token": access, "refresh_token": "refresh-1"});
        let session = Session::from_tokens(&serde_json::to_vec(&body).unwrap(), None).unwrap();
        assert_eq!(session.account, "account-1");
        assert_eq!(session.expires, 1_900_000_000);
        assert_eq!(session.refresh, "refresh-1");

        // A refresh that returns no new refresh token or account keeps the old ones.
        let renewed = json!({"access_token": jwt(&json!({"exp": 1u64}))});
        let renewed =
            Session::from_tokens(&serde_json::to_vec(&renewed).unwrap(), Some(&session)).unwrap();
        assert_eq!(renewed.account, "account-1");
        assert_eq!(renewed.refresh, "refresh-1");
        assert_eq!(renewed.expires, 1);
    }

    #[test]
    fn the_cleaned_text_comes_from_the_event_stream() {
        let completed = b"data: {\"type\":\"response.output_text.delta\",\"delta\":\"Hel\"}\n\n\
            data: {\"type\":\"response.output_text.delta\",\"delta\":\"lo.\"}\n\n\
            data: {\"type\":\"response.completed\",\"response\":{\"output\":[{\"content\":[{\"type\":\"output_text\",\"text\":\" Hello. \"}]}]}}\n\n";
        assert_eq!(cleaned_text(completed).as_deref(), Some("Hello."));
        let deltas_only = b"data: {\"type\":\"response.output_text.delta\",\"delta\":\"Hi\"}\n";
        assert_eq!(cleaned_text(deltas_only).as_deref(), Some("Hi"));
        let failed = b"data: {\"type\":\"response.output_text.delta\",\"delta\":\"Hi\"}\n\
            data: {\"type\":\"response.failed\"}\n";
        assert_eq!(cleaned_text(failed), None);
        assert_eq!(cleaned_text(b"data: [DONE]\n"), None);
    }

    #[test]
    fn a_clip_becomes_16_bit_mono_wav() {
        let wav = wav(&[0.0, 1.0, -1.0, 2.0]).unwrap();
        let reader = hound::WavReader::new(std::io::Cursor::new(wav)).unwrap();
        assert_eq!(reader.spec().sample_rate, 16_000);
        assert_eq!(reader.spec().channels, 1);
        let samples: Vec<i16> = reader.into_samples().map(Result::unwrap).collect();
        assert_eq!(samples, [0, i16::MAX, -i16::MAX, i16::MAX]);
    }
}
