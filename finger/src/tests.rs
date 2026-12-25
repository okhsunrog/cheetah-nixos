//! The service against a bridge and a PIN service that are played here.
use std::io::{BufRead, BufReader, Write};
use std::os::fd::AsRawFd;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::thread::JoinHandle;

use crate::serve::{Places, answer_line};

struct Phone {
    places: Places,
    directory: PathBuf,
    asked: Arc<Mutex<Vec<String>>>,
    /// Closing it is the end of the connection.
    client: Option<UnixStream>,
    ours: UnixStream,
}

/// What the bridge says to each command, in order.
fn play(listener: UnixListener, script: Vec<(&'static str, &'static str)>, asked: Arc<Mutex<Vec<String>>>) -> JoinHandle<()> {
    std::thread::spawn(move || {
        let (socket, _) = listener.accept().unwrap();
        let mut out = socket.try_clone().unwrap();
        writeln!(out, "READY 717 2360 121").unwrap();
        let mut lines = BufReader::new(socket).lines();
        for (command, says) in script {
            let Some(Ok(line)) = lines.next() else { return };
            asked.lock().unwrap().push(line.clone());
            assert_eq!(line, command);
            for word in says.split('|').filter(|s| !s.is_empty()) {
                // The other side may have hung up already.
                let _ = writeln!(out, "{word}");
            }
        }
        for line in lines.map_while(Result::ok) {
            asked.lock().unwrap().push(line);
        }
    })
}

impl Phone {
    fn new(name: &str, pin: Option<&str>, tries: &str, script: Vec<(&'static str, &'static str)>) -> (Self, JoinHandle<()>) {
        let directory = std::env::temp_dir().join(format!("cheetah-finger-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&directory);
        std::fs::create_dir(&directory).unwrap();
        let at = |file: &str| directory.join(file);
        let places = Places { bridge: at("bridge"), pin: at("pin"), right: at("right"), tries: at("tries") };
        if let Some(pin) = pin {
            std::fs::write(&places.right, pin).unwrap();
        }
        std::fs::write(&places.tries, tries).unwrap();
        let asked = Arc::default();
        let bridge = play(UnixListener::bind(&places.bridge).unwrap(), script, Arc::clone(&asked));
        let (client, ours) = UnixStream::pair().unwrap();
        (Self { places, directory, asked, client: Some(client), ours }, bridge)
    }

    /// The PIN service, for one question.
    fn pin_says(&self, reply: &'static str) -> JoinHandle<String> {
        let listener = UnixListener::bind(&self.places.pin).unwrap();
        std::thread::spawn(move || {
            let (mut socket, _) = listener.accept().unwrap();
            let mut line = String::new();
            BufReader::new(socket.try_clone().unwrap()).read_line(&mut line).unwrap();
            writeln!(socket, "{reply}").unwrap();
            line.trim().into()
        })
    }

    fn ask(&self, request: &str) -> Vec<String> {
        let mut said = vec![];
        answer_line(&self.places, request, self.ours.as_raw_fd(), &mut |line: String| {
            said.push(line);
            Ok(())
        });
        said
    }
}

impl Drop for Phone {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.directory);
    }
}

/// Uptime is a big number: a PIN at 1 s is recent only on a fresh machine.
fn now() -> String {
    std::fs::read_to_string("/proc/uptime").unwrap().split('.').next().unwrap().into()
}

const WAIT: &str = r#"{"finger":"wait","at":[717,2360,121]}"#;

#[test]
fn the_right_finger_opens_after_a_poor_picture() {
    let now = now();
    let (phone, _bridge) = Phone::new(
        "right",
        Some(&now),
        &format!("{now} 2"),
        vec![("LIST", "LIST 7"), ("AUTH", "FINGER NEEDED|FINGER DOWN|ACQUIRED 8 0|ACQUIRED 2 0|FINGER UP|FINGER DOWN|ACQUIRED 8 0|MATCH 7")],
    );
    let seen = r#"{"finger":"seen"}"#;
    assert_eq!(phone.ask(r#"{"do":"look"}"#), [WAIT, seen, r#"{"finger":"again"}"#, seen, r#"{"finger":"open"}"#]);
    // The misses before it are forgiven.
    assert_eq!(std::fs::read_to_string(&phone.places.tries).unwrap(), format!("{now} 0\n"));
}

#[test]
fn four_strangers_and_only_the_pin_opens() {
    let now = now();
    let miss = "FINGER DOWN|ACQUIRED 8 0|NOMATCH|FINGER UP";
    let script = vec![("LIST", "LIST 7"), ("AUTH", miss), ("AUTH", miss), ("AUTH", miss), ("AUTH", miss)];
    let (phone, _bridge) = Phone::new("strangers", Some(&now), &format!("{now} 0"), script);
    let said = phone.ask(r#"{"do":"look"}"#);
    assert_eq!(said.iter().filter(|l| l.contains("no")).count(), 4);
    assert_eq!(said.last().unwrap(), r#"{"finger":"pin","why":"tired"}"#);
    // The next look does not even ask the sensor.
    assert_eq!(phone.ask(r#"{"do":"look"}"#), [r#"{"finger":"pin","why":"tired"}"#]);
}

#[test]
fn a_new_pin_forgives_and_the_sensor_hears_of_it() {
    let now = now();
    let script = vec![("LIST", "LIST 7"), ("RESETLOCKOUT", "OK"), ("AUTH", "MATCH 7")];
    let (phone, _bridge) = Phone::new("forgives", Some(&now), "1 4", script);
    assert_eq!(phone.ask(r#"{"do":"look"}"#), [WAIT, r#"{"finger":"open"}"#]);
}

#[test]
fn no_finger_before_the_first_pin() {
    let (phone, _bridge) = Phone::new("restart", None, "", vec![]);
    assert_eq!(phone.ask(r#"{"do":"look"}"#), [r#"{"finger":"pin","why":"restart"}"#]);
    assert!(phone.asked.lock().unwrap().is_empty());
}

#[test]
fn hanging_up_ends_the_look() {
    let now = now();
    let (mut phone, bridge) = Phone::new("gone", Some(&now), &format!("{now} 0"), vec![("LIST", "LIST 7"), ("AUTH", "FINGER NEEDED")]);
    phone.client.take();
    assert_eq!(phone.ask(r#"{"do":"look"}"#), [WAIT]);
    bridge.join().unwrap();
    assert_eq!(phone.asked.lock().unwrap().last().unwrap(), "CANCEL");
}

#[test]
fn a_finger_is_added_only_with_the_right_pin() {
    let script = vec![("ENROLL", "FINGER NEEDED|FINGER DOWN|ACQUIRED 1 0|PROGRESS 9 2|FINGER UP|FINGER DOWN|PROGRESS 9 0|ENROLLED 9")];
    let (phone, _bridge) = Phone::new("add", None, "", script);
    let pin = phone.pin_says(r#"{"ok":true,"pin":true,"wait":0}"#);
    let seen = r#"{"finger":"seen"}"#;
    assert_eq!(phone.ask(r#"{"do":"add","pin":"271828"}"#), [WAIT, seen, r#"{"left":2}"#, seen, r#"{"left":0}"#, r#"{"added":9}"#]);
    assert_eq!(pin.join().unwrap(), r#"{"do":"check","pin":"271828"}"#);

    let (phone, _bridge) = Phone::new("refused", None, "", vec![]);
    phone.pin_says(r#"{"ok":false,"pin":true,"wait":0}"#);
    assert_eq!(phone.ask(r#"{"do":"add","pin":"111111"}"#), [r#"{"refused":true}"#]);
    assert!(phone.asked.lock().unwrap().is_empty());
}

#[test]
fn a_request_cannot_smuggle_anything_past_the_pin() {
    for bad in [r#"{"do":"add","pin":"1\"}"}"#, r#"{"do":"add","pin":""}"#, r#"{"do":"open"}"#, ""] {
        let (phone, _bridge) = Phone::new("smuggle", None, "", vec![]);
        let said = phone.ask(bad);
        assert!(said.len() == 1 && said[0].starts_with(r#"{"error""#), "{bad}: {said:?}");
    }
}

#[test]
fn without_a_pin_the_fingers_go() {
    let (phone, _bridge) = Phone::new("nopin", None, "", vec![("LIST", "LIST 7 8"), ("DELETE 7", "DELETED 7"), ("DELETE 8", "DELETED 8")]);
    phone.pin_says(r#"{"ok":true,"pin":false,"wait":0}"#);
    assert_eq!(phone.ask(r#"{"do":"status"}"#), [r#"{"ready":true,"fingers":[],"pin":"nobody"}"#]);
}
