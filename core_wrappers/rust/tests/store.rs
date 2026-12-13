//! The API itself: errors, closing, threads and the disk backend.
#[path = "support/json.rs"]
mod json;

use comb::{Error, Store};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::thread;

const EMPTY: &str = r#"{"backend":"memory","notes":[]}"#;
const PING: &str = r#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#;

/// A new directory, removed when dropped.
struct Directory(PathBuf);

impl Directory {
    fn new(name: &str) -> Directory {
        let path = std::env::temp_dir().join(format!("comb-rust-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&path);
        fs::create_dir(&path).unwrap();
        Directory(path)
    }

    fn config(&self) -> String {
        disk(&self.0)
    }
}

impl Drop for Directory {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn disk(root: &Path) -> String {
    let root = json::Value::String(root.to_str().unwrap().into()).to_json();
    format!(r#"{{"backend":"disk","root":{root}}}"#)
}

fn assert_code(error: Error, code: i32, name: &str) {
    assert_eq!(error.code(), Some(code), "{error}");
    assert_eq!(error.name(), Some(name), "{error}");
    let text = error.to_string();
    assert!(
        text.starts_with(&format!("{name} ({code}): ")),
        "no code, name and message: {text}"
    );
}

fn is_error(result: &str) -> bool {
    json::parse(result).get("isError") == Some(&json::Value::Bool(true))
}

#[test]
fn versions_come_from_the_library() {
    assert_eq!(comb::version(), env!("CARGO_PKG_VERSION"));
    assert_eq!(comb::abi_version(), 1);
}

#[test]
fn a_request_gets_a_response_and_a_notification_does_not() {
    let store = Store::open(EMPTY).unwrap();
    let response = store.handle(PING).unwrap().expect("a response");
    assert_eq!(
        json::parse(&response),
        json::parse(r#"{"jsonrpc":"2.0","id":1,"result":{}}"#)
    );
    let notification = r#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#;
    assert_eq!(store.handle(notification).unwrap(), None);
    // A bad message is answered; the call does not fail.
    assert!(store.handle("").unwrap().unwrap().contains("-32700"));
}

#[test]
fn open_failures_carry_the_code_name_and_message() {
    for config in ["", "{", r#"{"backend":"disk"}"#] {
        assert_code(
            Store::open(config).unwrap_err(),
            3,
            "COMB_ERR_INVALID_CONFIG",
        );
    }
    let directory = Directory::new("open-failures");
    let file = directory.0.join("file.md");
    fs::write(&file, "x").unwrap();
    for root in [directory.0.join("missing"), file] {
        let error = Store::open(&disk(&root)).unwrap_err();
        assert!(error.to_string().contains("root"), "{error}");
        assert_code(error, 4, "COMB_ERR_ROOT_NOT_FOUND");
    }
    // An `std::error::Error`, so `?` can box it.
    let boxed: Box<dyn std::error::Error + Send + Sync> = Store::open("").unwrap_err().into();
    assert!(boxed.to_string().contains("COMB_ERR_INVALID_CONFIG"));
}

#[test]
fn call_tool_returns_the_tool_result() {
    let store = Store::open(EMPTY).unwrap();
    let written = store
        .call_tool("write_note", r##"{"path":"a.md","content":"# A\n"}"##)
        .unwrap();
    assert!(!is_error(&written), "{written}");
    let read = store.call_tool("get_note", r#" {"path":"a"} "#).unwrap();
    assert!(!is_error(&read), "{read}");
    assert!(json::parse(&read).get("structuredContent").is_some());
    // A tool that cannot do its work is a result, not an `Err`.
    let missing = store.call_tool("get_note", r#"{"path":"nope"}"#).unwrap();
    assert!(is_error(&missing), "{missing}");
}

#[test]
fn an_unknown_tool_is_a_json_rpc_error() {
    let store = Store::open(EMPTY).unwrap();
    for name in ["nope", "quote\" and \\ and \n"] {
        let Err(Error::Rpc(error)) = store.call_tool(name, "{}") else {
            panic!("{name} was accepted");
        };
        assert_eq!(
            json::parse(&error).get("code"),
            Some(&json::Value::Number("-32602".into())),
            "{error}"
        );
    }
}

#[test]
fn arguments_cannot_change_which_tool_runs() {
    let store =
        Store::open(r#"{"backend":"memory","notes":[{"key":"a.md","body":"a\n","modified":1}]}"#)
            .unwrap();
    for arguments in [
        "",
        "[]",
        r#"{"path":"a.md"},"name":"delete_note""#,
        r#"{"path":"a.md"},"name":"delete_note","x":{}"#,
    ] {
        assert_code(
            store.call_tool("get_note", arguments).unwrap_err(),
            1,
            "COMB_ERR_INVALID_ARGUMENT",
        );
    }
    assert!(!is_error(
        &store.call_tool("get_note", r#"{"path":"a"}"#).unwrap()
    ));
}

#[test]
fn dropping_and_closing_release_the_store() {
    // Returned text is owned by Rust, so it outlives its store.
    let response = {
        let store = Store::open(EMPTY).unwrap();
        store.handle(PING).unwrap().unwrap()
    };
    assert!(response.contains("result"));

    for _ in 0..1000 {
        let store = Store::open(EMPTY).unwrap();
        store.handle(PING).unwrap();
        store.close();
        assert!(Store::open("{").is_err());
    }
}

#[test]
fn threads_share_a_store() {
    let store = Arc::new(Store::open(EMPTY).unwrap());
    let threads: Vec<_> = (0..8)
        .map(|thread| {
            let store = Arc::clone(&store);
            thread::spawn(move || {
                for note in 0..50 {
                    let path = format!("{thread}-{note}.md");
                    let written = store
                        .call_tool(
                            "write_note",
                            &format!(r#"{{"path":"{path}","content":"{thread} {note}\n"}}"#),
                        )
                        .unwrap();
                    assert!(!is_error(&written), "{written}");
                    let read = store
                        .call_tool("get_note", &format!(r#"{{"path":"{path}"}}"#))
                        .unwrap();
                    assert!(read.contains(&format!("{thread} {note}")), "{read}");
                }
            })
        })
        .collect();
    for thread in threads {
        thread.join().unwrap();
    }
}

#[test]
fn notes_on_disk_outlive_the_store() {
    let directory = Directory::new("disk");
    fs::write(directory.0.join("there.md"), "already here\n").unwrap();

    let store = Store::open(&directory.config()).unwrap();
    assert!(store
        .call_tool("get_note", r#"{"path":"there"}"#)
        .unwrap()
        .contains("already here"));
    let written = store
        .call_tool("write_note", r#"{"path":"sub/new.md","content":"new\n"}"#)
        .unwrap();
    assert!(!is_error(&written), "{written}");
    drop(store);

    assert_eq!(
        fs::read_to_string(directory.0.join("sub/new.md")).unwrap(),
        "new\n"
    );
    let store = Store::open(&directory.config()).unwrap();
    assert!(!is_error(
        &store
            .call_tool("get_note", r#"{"path":"sub/new"}"#)
            .unwrap()
    ));
}
