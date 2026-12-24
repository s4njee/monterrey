//! Read aloud on Linux (backlog B15.5). WebKitGTK gives a page no voices, so the
//! app asks Speech Dispatcher, which every Linux desktop's screen reader uses, over
//! its socket (the SSIP protocol). Elsewhere the page uses the system's voices itself.
//! Nothing leaves the computer unless its owner set up a voice of their own that does.
use std::collections::HashSet;
use std::sync::Mutex;

use serde_json::{Value, json};

use crate::Response;

const NONE: &str = "This computer has no speech service. Install Speech Dispatcher and a voice, such as espeak-ng.";
/// A sentence, as the page cuts them, with room to spare.
const LONGEST: usize = 8000;

#[derive(Default)]
pub(crate) struct Speech {
    /// Stops what's being said: the connection it's said on, and its turn.
    talking: Mutex<(u64, Option<ssip::Stop>)>,
}

/// How fast, on Speech Dispatcher's scale from -100 to 100. Its voices go about two and a half
/// times as fast at 100, and half as fast at -100.
fn rate(speed: f64) -> i32 {
    let speed = speed.clamp(0.5, 3.0);
    let scaled = if speed >= 1.0 { (speed - 1.0) / 1.5 } else { (speed - 1.0) / 0.5 };
    (scaled * 100.0).round().clamp(-100.0, 100.0) as i32
}

/// `name\tlanguage\tvariant`, as the service lists its voices.
fn voice(line: &str) -> Option<Value> {
    let mut parts = line.split('\t');
    let (name, language) = (parts.next()?.trim(), parts.next()?.trim());
    let variant = parts.next().map_or("", str::trim);
    if name.is_empty() || language.is_empty() || language.eq_ignore_ascii_case("none") {
        return None;
    }
    let language = match variant {
        "" | "none" | "NULL" | "(null)" => language.to_string(),
        country if language.contains(['-', '_']) || country.len() != 2 => language.to_string(),
        country => format!("{language}-{country}"),
    };
    Some(json!({"id": name, "name": name, "language": language, "network": false}))
}

/// The voices, without espeak-ng's variants ("English (America)+Alex"): it lists a hundred of each.
fn voices(lines: &[String]) -> Vec<Value> {
    let names: HashSet<&str> = lines.iter().filter_map(|line| line.split('\t').next()).collect();
    let own = |line: &&String| {
        let name = line.split('\t').next().unwrap_or("");
        !name.rsplit_once('+').is_some_and(|(plain, _)| names.contains(plain))
    };
    lines.iter().filter(own).filter_map(|line| voice(line)).collect()
}

/// Text for one SSIP message: lines end in CR LF, and one that's a single dot would end the message.
fn message(text: &str) -> String {
    let mut out = String::with_capacity(text.len() + 8);
    for line in text.lines() {
        if line.starts_with('.') {
            out.push('.');
        }
        out.extend(line.chars().filter(|c| !c.is_control()));
        out.push_str("\r\n");
    }
    out.push_str(".\r\n");
    out
}

/// A setting's value goes on the command's own line.
fn word(value: &str) -> Option<&str> {
    let value = value.trim();
    (!value.is_empty() && value.len() <= 200 && !value.contains(char::is_control)).then_some(value)
}

impl Speech {
    pub fn voices(&self) -> Response {
        match ssip::Connection::open().and_then(|mut speech| speech.ask("LIST SYNTHESIS_VOICES")) {
            Ok(lines) => {
                let voices = voices(&lines);
                Response::json(&json!({"voices": voices})).no_store()
            }
            Err(_) => Response::error(503, NONE),
        }
    }

    /// Says one sentence, and answers when it has been said or stopped.
    pub fn speak(&self, body: &Value) -> Response {
        let text = body["text"].as_str().unwrap_or("").trim();
        if text.is_empty() || text.len() > LONGEST {
            return Response::error(400, "Choose a sentence to read aloud.");
        }
        self.stop();
        let mut speech = match ssip::Connection::open() {
            Ok(speech) => speech,
            Err(_) => return Response::error(503, NONE),
        };
        let turn = {
            let Ok(mut talking) = self.talking.lock() else { return Response::error(500, NONE) };
            talking.0 += 1;
            talking.1 = speech.stopper().ok();
            talking.0
        };
        let mut settings = vec!["SET SELF NOTIFICATION ALL ON".to_string()];
        settings.extend(body["language"].as_str().and_then(word).map(|l| format!("SET SELF LANGUAGE {l}")));
        settings.extend(body["voice"].as_str().and_then(word).map(|v| format!("SET SELF SYNTHESIS_VOICE {v}")));
        settings.push(format!("SET SELF RATE {}", rate(body["speed"].as_f64().unwrap_or(1.0))));
        // A voice or language it doesn't know leaves the usual one.
        let ready = settings.iter().try_for_each(|line| match speech.ask(line) {
            Err(error) if error.kind() != std::io::ErrorKind::InvalidInput => Err(error),
            _ => Ok(()),
        });
        let said = ready.and_then(|()| speech.say(&message(text)));
        if let Ok(mut talking) = self.talking.lock()
            && talking.0 == turn
        {
            talking.1 = None;
        }
        match said {
            Ok(done) => Response::json(&json!({"done": done})).no_store(),
            Err(_) => Response::error(503, "The computer's speech service stopped answering."),
        }
    }

    pub fn stop(&self) {
        if let Ok(mut talking) = self.talking.lock()
            && let Some(stop) = talking.1.take()
        {
            stop.now();
        }
    }
}

#[cfg(all(unix, not(target_os = "macos")))]
mod ssip {
    use std::io::{BufRead, BufReader, Error, ErrorKind, Result, Write};
    use std::os::unix::net::UnixStream;
    use std::path::PathBuf;
    use std::process::{Command, Stdio};
    use std::sync::{Arc, Mutex, PoisonError};
    use std::time::Duration;

    /// A sentence of 400 letters takes about a minute at half the speed.
    const SAYING: Duration = Duration::from_secs(180);
    const ANSWERING: Duration = Duration::from_secs(5);

    pub struct Connection {
        lines: BufReader<UnixStream>,
        /// Whether it was stopped. Held while the sentence is sent, or the stop would be read out with it.
        stopped: Arc<Mutex<bool>>,
    }

    /// Ends what's being said on a connection. Closing it wouldn't: the service goes on to the end.
    pub struct Stop(UnixStream, Arc<Mutex<bool>>);

    impl Stop {
        pub fn now(self) {
            let mut stopped = self.1.lock().unwrap_or_else(PoisonError::into_inner);
            *stopped = true;
            let mut stream = &self.0;
            let _ = stream.write_all(b"CANCEL SELF\r\n");
        }
    }

    fn socket() -> Option<PathBuf> {
        // SPEECHD_ADDRESS=unix_socket:/path, as its own library reads it.
        if let Ok(address) = std::env::var("SPEECHD_ADDRESS")
            && let Some(path) = address.strip_prefix("unix_socket:")
        {
            return Some(path.into());
        }
        let runtime = std::env::var_os("XDG_RUNTIME_DIR")?;
        Some(PathBuf::from(runtime).join("speech-dispatcher/speechd.sock"))
    }

    impl Connection {
        pub fn open() -> Result<Self> {
            let path = socket().ok_or(ErrorKind::NotFound)?;
            let stream = UnixStream::connect(&path).or_else(|_| {
                // It starts when it's first needed.
                let started = Command::new("speech-dispatcher")
                    .arg("--spawn")
                    .stdin(Stdio::null())
                    .stdout(Stdio::null())
                    .stderr(Stdio::null())
                    .status()?;
                if !started.success() {
                    return Err(Error::from(ErrorKind::NotFound));
                }
                UnixStream::connect(&path)
            })?;
            stream.set_read_timeout(Some(ANSWERING))?;
            stream.set_write_timeout(Some(ANSWERING))?;
            let mut speech = Self { lines: BufReader::new(stream), stopped: Arc::default() };
            speech.ask("SET SELF CLIENT_NAME reader:cafe:aloud")?;
            Ok(speech)
        }

        pub fn stopper(&self) -> Result<Stop> {
            Ok(Stop(self.lines.get_ref().try_clone()?, self.stopped.clone()))
        }

        fn send(&mut self, text: &str) -> Result<()> {
            self.lines.get_mut().write_all(text.as_bytes())
        }

        /// One answer: its number, and the lines that came before its last.
        fn answer(&mut self) -> Result<(u16, Vec<String>)> {
            let mut found = Vec::new();
            loop {
                let mut line = String::new();
                if self.lines.read_line(&mut line)? == 0 {
                    return Err(ErrorKind::UnexpectedEof.into());
                }
                let line = line.trim_end();
                let code = line.get(..3).and_then(|code| code.parse().ok()).ok_or(ErrorKind::InvalidData)?;
                if line.as_bytes().get(3) != Some(&b'-') {
                    return Ok((code, found));
                }
                found.push(line[4..].to_string());
            }
        }

        pub fn ask(&mut self, command: &str) -> Result<Vec<String>> {
            self.send(&format!("{command}\r\n"))?;
            match self.answer()? {
                (200..=299, lines) => Ok(lines),
                _ => Err(ErrorKind::InvalidInput.into()),
            }
        }

        /// Whether it was said to its end.
        pub fn say(&mut self, message: &str) -> Result<bool> {
            let stopped = self.stopped.clone();
            {
                let stopped = stopped.lock().unwrap_or_else(PoisonError::into_inner);
                if *stopped {
                    return Ok(false);
                }
                self.ask("SPEAK")?;
                self.send(message)?;
            }
            self.lines.get_ref().set_read_timeout(Some(SAYING))?;
            loop {
                match self.answer()?.0 {
                    702 => return Ok(true),
                    703 => return Ok(false),
                    300..=599 => return Err(ErrorKind::InvalidInput.into()),
                    _ => {} // queued, begun, paused, or an answer to CANCEL
                }
            }
        }
    }
}

#[cfg(not(all(unix, not(target_os = "macos"))))]
mod ssip {
    use std::io::{ErrorKind, Result};

    pub struct Connection;
    pub struct Stop;

    impl Stop {
        pub fn now(self) {}
    }

    impl Connection {
        pub fn open() -> Result<Self> {
            Err(ErrorKind::Unsupported.into())
        }

        pub fn stopper(&self) -> Result<Stop> {
            Ok(Stop)
        }

        pub fn ask(&mut self, _: &str) -> Result<Vec<String>> {
            Err(ErrorKind::Unsupported.into())
        }

        pub fn say(&mut self, _: &str) -> Result<bool> {
            Err(ErrorKind::Unsupported.into())
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn speeds() {
        assert_eq!([0.5, 0.75, 1.0, 1.25, 2.5, 3.0, 9.0].map(rate), [-100, -50, 0, 17, 100, 100, 100]);
    }

    #[test]
    fn voice_list() {
        let lines = ["English\ten\tnone", "English+Alex\ten\tAlex", "C+Own\ten\tnone"].map(String::from);
        let names: Vec<_> = voices(&lines).iter().map(|v| v["name"].as_str().unwrap().to_string()).collect();
        assert_eq!(names, ["English", "C+Own"]);
        let language = |line| voice(line).map(|v| v["language"].as_str().unwrap_or("").to_string());
        assert_eq!(language("English (America)\ten-US\tnone").as_deref(), Some("en-US"));
        assert_eq!(language("Claire\tfr\tCA").as_deref(), Some("fr-CA"));
        assert_eq!(language("English+Alex\ten\tAlex").as_deref(), Some("en"));
        assert_eq!(language("nothing"), None);
        assert_eq!(voice("Ann\ten\tnone").unwrap()["id"], "Ann");
    }

    #[test]
    fn a_message_ends_only_at_its_end() {
        assert_eq!(message("One.\n.\n..two\u{7}"), "One.\r\n..\r\n...two\r\n.\r\n");
        assert_eq!(word("Ann\r\nSET SELF RATE 100"), None);
        assert_eq!(word(" Ann "), Some("Ann"));
    }

    #[cfg(all(unix, not(target_os = "macos")))]
    #[test]
    fn says_a_sentence_and_stops_one() {
        use std::io::{BufRead, BufReader, Write};
        use std::os::unix::net::UnixListener;
        use std::sync::Arc;
        use std::time::Duration;

        // A stand-in for the service, which finishes "short" and keeps on with anything else.
        let folder = tempfile::tempdir().unwrap();
        let path = folder.path().join("speechd.sock");
        let listener = UnixListener::bind(&path).unwrap();
        // SAFETY: nothing else in these tests reads or sets this variable.
        unsafe { std::env::set_var("SPEECHD_ADDRESS", format!("unix_socket:{}", path.display())) };
        std::thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                std::thread::spawn(move || {
                    let mut out = stream.try_clone().unwrap();
                    let mut lines = BufReader::new(stream).lines().map_while(Result::ok);
                    while let Some(line) = lines.next() {
                        let answer = match line.as_str() {
                            "LIST SYNTHESIS_VOICES" => {
                                "249-Ann\ten\tnone\r\n249-Claire\tfr\tnone\r\n249 OK VOICE LIST SENT\r\n"
                            }
                            "SET SELF SYNTHESIS_VOICE Gone" => "309 ERR\r\n",
                            "CANCEL SELF" => "210 OK CANCELED\r\n703-1\r\n703-1\r\n703 CANCELED\r\n",
                            "SPEAK" => {
                                out.write_all(b"230 OK RECEIVING DATA\r\n").unwrap();
                                let text: Vec<_> = lines.by_ref().take_while(|line| line != ".").collect();
                                if text == ["short"] {
                                    "225-1\r\n225 OK MESSAGE QUEUED\r\n701-1\r\n701-1\r\n701 BEGIN\r\n702-1\r\n702-1\r\n702 END\r\n"
                                } else {
                                    "225-1\r\n225 OK MESSAGE QUEUED\r\n701-1\r\n701-1\r\n701 BEGIN\r\n"
                                }
                            }
                            _ => "200 OK\r\n",
                        };
                        out.write_all(answer.as_bytes()).unwrap();
                    }
                });
            }
        });

        let speech = Arc::new(Speech::default());
        let read = |response: Response| serde_json::from_slice::<Value>(&response.body).unwrap();
        assert_eq!(read(speech.voices())["voices"][1]["language"], "fr");
        assert_eq!(read(speech.speak(&json!({"text": "short", "voice": "Gone", "speed": 2})))["done"], true);
        let talking = {
            let speech = speech.clone();
            std::thread::spawn(move || speech.speak(&json!({"text": "a long one"})))
        };
        std::thread::sleep(Duration::from_millis(200));
        speech.stop();
        assert_eq!(read(talking.join().unwrap())["done"], false);
        assert_eq!(speech.speak(&json!({"text": " "})).status, 400);
    }
}
