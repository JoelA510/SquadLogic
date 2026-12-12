use super::protocol::{Project, CALLBACK};
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use sha2::{Digest, Sha256};
use std::{
    io::{BufRead, BufReader, Write},
    net::{TcpListener, TcpStream},
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc::{self, Receiver, TryRecvError},
        Arc,
    },
    thread,
    time::{Duration, Instant},
};
use tauri::Url;
use zeroize::Zeroizing;
mod packaged;
pub(crate) use packaged::handle_activation;

const BUSY: &str = "CONNECTION_CALLBACK: Another sign-in is using the desktop callback. Finish or cancel it and try again.";
pub(super) enum ResultCode {
    Approved(Zeroizing<String>),
    Denied,
    Expired,
}
pub(super) struct Handoff {
    pub verifier: Zeroizing<String>,
    stop: Arc<AtomicBool>,
    result: Return,
}
enum Return {
    Browser(Receiver<ResultCode>),
    Package(packaged::Pending),
}

fn nonce() -> Result<Zeroizing<String>, String> {
    let mut bytes = Zeroizing::new([0u8; 32]);
    getrandom::fill(&mut bytes[..])
        .map_err(|_| "CONNECTION_START: Windows could not start this sign-in.")?;
    Ok(Zeroizing::new(URL_SAFE_NO_PAD.encode(*bytes)))
}

impl Handoff {
    pub fn start(project: &Project) -> Result<(Self, Url), String> {
        if crate::isolation::isolated()? {
            let state = format!("ac1.{}", nonce()?.as_str());
            let (verifier, url) = Self::request(project, &state)?;
            let result = Return::Package(packaged::Pending::new(state)?);
            return Ok((
                Self {
                    verifier,
                    stop: Arc::new(AtomicBool::new(false)),
                    result,
                },
                url,
            ));
        }
        let listener = TcpListener::bind(("127.0.0.1", 47963)).map_err(|_| BUSY)?;
        Self::with_listener(project, listener)
    }

    fn request(project: &Project, state: &str) -> Result<(Zeroizing<String>, Url), String> {
        let verifier = nonce()?;
        let challenge = URL_SAFE_NO_PAD.encode(Sha256::digest(verifier.as_bytes()));
        let mut url = Url::parse(&format!(
            "{}/auth/v1/oauth/authorize",
            project.deployment.api_origin
        ))
        .map_err(|_| BUSY)?;
        url.query_pairs_mut().extend_pairs([
            ("client_id", project.client_id.to_string().as_str()),
            ("redirect_uri", CALLBACK),
            ("response_type", "code"),
            // The desktop uses the access and refresh tokens. Asking for an ID
            // token would require asymmetric ID-token signing on every deployment.
            ("scope", "email"),
            ("state", state),
            ("code_challenge", &challenge),
            ("code_challenge_method", "S256"),
        ]);
        Ok((verifier, url))
    }

    fn with_listener(project: &Project, listener: TcpListener) -> Result<(Self, Url), String> {
        listener.set_nonblocking(true).map_err(|_| BUSY)?;
        let state = nonce()?;
        let (verifier, url) = Self::request(project, &state)?;
        let stop = Arc::new(AtomicBool::new(false));
        let canceled = Arc::clone(&stop);
        let (send, result) = mpsc::sync_channel(1);
        thread::Builder::new()
            .name("desktop-sign-in".into())
            .spawn(move || {
                let deadline = Instant::now() + Duration::from_secs(300);
                let result = loop {
                    if canceled.load(Ordering::Acquire) {
                        return;
                    }
                    if Instant::now() >= deadline {
                        break ResultCode::Expired;
                    }
                    match listener.accept() {
                        Ok((mut stream, address)) if address.ip().is_loopback() => {
                            if let Some(result) = receive(&mut stream, &state) {
                                break result;
                            }
                        }
                        Ok(_) => continue,
                        Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                            thread::sleep(Duration::from_millis(45))
                        }
                        Err(_) => break ResultCode::Expired,
                    }
                };
                drop(listener);
                // The initiating profile may have been locked or switched.
                let _ = send.send(result);
            })
            .map_err(|_| BUSY)?;
        Ok((
            Self {
                verifier,
                stop,
                result: Return::Browser(result),
            },
            url,
        ))
    }

    pub fn poll(&mut self) -> Option<ResultCode> {
        let receiver = match &mut self.result {
            Return::Browser(receiver) => receiver,
            Return::Package(pending) => return pending.poll(),
        };
        match receiver.try_recv() {
            Ok(result) => Some(result),
            Err(TryRecvError::Empty) => None,
            Err(TryRecvError::Disconnected) => Some(ResultCode::Expired),
        }
    }
}

impl Drop for Handoff {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Release)
    }
}

fn parameters(path: &str, expected_state: &str) -> Option<ResultCode> {
    let (route, query) = path.split_once('?')?;
    if route != "/desktop/callback" || query.len() > 4096 || query.contains('#') {
        return None;
    }
    let url = Url::parse(&format!("{CALLBACK}?{query}")).ok()?;
    let mut state = None;
    let mut code = None;
    let mut error = None;
    for (name, value) in url.query_pairs() {
        match name.as_ref() {
            "state" if state.is_none() => state = Some(value.into_owned()),
            "code" if code.is_none() => code = Some(value.into_owned()),
            "error" if error.is_none() => error = Some(value.into_owned()),
            "error_description" => {}
            _ => return None,
        }
    }
    if state.as_deref() != Some(expected_state) {
        return None;
    }
    match (code, error.as_deref()) {
        (Some(value), None)
            if !value.is_empty()
                && value.len() <= 2048
                && value
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"-._~".contains(&b)) =>
        {
            Some(ResultCode::Approved(Zeroizing::new(value)))
        }
        (None, Some("access_denied")) => Some(ResultCode::Denied),
        _ => None,
    }
}

fn receive(stream: &mut TcpStream, state: &str) -> Option<ResultCode> {
    // Limit both elapsed time and bytes per local callback connection.
    // On Windows an accepted socket inherits the listener's nonblocking mode.
    // A browser may send its legitimate request line after the connection is accepted.
    stream.set_nonblocking(false).ok()?;
    let deadline = Instant::now() + Duration::from_secs(2);
    let mut reader = BufReader::new(&mut *stream);
    let mut request = Vec::new();
    loop {
        let remaining = deadline.checked_duration_since(Instant::now())?;
        if remaining.is_zero() {
            return None;
        }
        reader.get_ref().set_read_timeout(Some(remaining)).ok()?;
        let size = {
            let part = reader.fill_buf().ok()?;
            if part.is_empty() || part.len() + request.len() > 8192 {
                return None;
            }
            request.extend_from_slice(part);
            part.len()
        };
        reader.consume(size);
        if request.windows(4).any(|p| p == b"\r\n\r\n") {
            break;
        }
    }
    let headers = std::str::from_utf8(&request)
        .ok()?
        .split_once("\r\n\r\n")?
        .0;
    let mut lines = headers.split("\r\n");
    let mut request_line = lines.next()?.split(' ');
    let method = request_line.next()?;
    let path = request_line.next()?;
    let protocol = request_line.next()?;
    let hosts: Vec<_> = lines
        .filter_map(|line| line.split_once(':'))
        .filter(|(k, _)| k.eq_ignore_ascii_case("host"))
        .map(|(_, v)| v.trim())
        .collect();
    let result = if method == "GET"
        && matches!(protocol, "HTTP/1.0" | "HTTP/1.1")
        && request_line.next().is_none()
        && hosts == ["127.0.0.1:47963"]
    {
        parameters(path, state)
    } else {
        None
    };
    let (status, body) = match &result {
        Some(ResultCode::Approved(_)) => (
            "200 OK",
            "You can return to SquadLogic Desktop to choose your league.",
        ),
        Some(ResultCode::Denied) => (
            "200 OK",
            "Sign-in canceled. You can return to SquadLogic Desktop.",
        ),
        _ => (
            "400 Bad Request",
            "This callback does not match the current desktop sign-in.",
        ),
    };
    stream
        .set_write_timeout(Some(Duration::from_secs(1)))
        .ok()?;
    // A closed browser tab does not invalidate a correctly received callback.
    let _=write!(stream,"HTTP/1.1 {status}\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Security-Policy: default-src 'none'\r\nConnection: close\r\nContent-Length: {}\r\n\r\n{body}",body.len());
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn desktop_requests_an_access_token_with_pkce_without_requiring_an_id_token() {
        let project = Project {
            deployment: crate::local_connections::protocol::Deployment {
                api_origin: "https://project.example".into(),
                auth_origin: "https://league.example".into(),
                public_key: "sb_publishable_example".into(),
            },
            client_id: uuid::Uuid::new_v4(),
        };
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let (handoff, url) = Handoff::with_listener(&project, listener).unwrap();
        let query: std::collections::HashMap<_, _> = url.query_pairs().collect();
        assert_eq!(query["scope"], "email");
        assert_eq!(query["redirect_uri"], CALLBACK);
        assert_eq!(query["code_challenge_method"], "S256");
        assert_eq!(
            query["code_challenge"],
            URL_SAFE_NO_PAD.encode(Sha256::digest(handoff.verifier.as_bytes()))
        );
    }

    #[test]
    fn callback_waits_for_a_browser_to_finish_its_request() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let mut browser = TcpStream::connect(listener.local_addr().unwrap()).unwrap();
        let (mut server, _) = listener.accept().unwrap();
        server.set_nonblocking(true).unwrap();
        let worker = thread::spawn(move || receive(&mut server, "fixture"));
        thread::sleep(Duration::from_millis(70));
        browser.write_all(b"GET /desktop/callback?state=fixture&error=access_denied HTTP/1.1\r\nHost: 127.0.0.1:47963\r\n\r\n").unwrap();
        assert!(matches!(worker.join().unwrap(), Some(ResultCode::Denied)));
    }
    #[test]
    fn callback_binds_one_state_and_one_decision() {
        assert!(matches!(
            parameters("/desktop/callback?code=a1&state=fixture", "fixture"),
            Some(ResultCode::Approved(_))
        ));
        assert!(matches!(parameters("/desktop/callback?error=access_denied&error_description=User+declined&state=fixture","fixture"),Some(ResultCode::Denied)));
        for path in [
            "/desktop/callback?code=a1&state=other",
            "/desktop/callback?code=a&code=b&state=fixture",
            "/other?code=a&state=fixture",
            "/desktop/callback?code=a&error=access_denied&state=fixture",
        ] {
            assert!(parameters(path, "fixture").is_none());
        }
    }
}
