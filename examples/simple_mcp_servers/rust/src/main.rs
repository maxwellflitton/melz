//! An MCP server over stdin and stdout that serves a folder of notes.

use std::error::Error;
use std::io::{self, BufRead, Write};

fn main() -> Result<(), Box<dyn Error>> {
    // 1. Read the arguments. Unknown ones are refused, so that a misspelt
    //    --read-only cannot leave the notes writable.
    let (mut vault, mut read_only) = (None, false);
    let mut args = std::env::args().skip(1);
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--vault" => vault = args.next(),
            "--read-only" => read_only = true,
            _ => return Err(format!("unknown argument: {arg}").into()),
        }
    }
    let vault = vault.ok_or("--vault <path> is required")?;

    // 2. Open the store. The config is JSON text, so escape the path.
    let root = vault.replace('\\', r"\\").replace('"', r#"\""#);
    let store = comb::Store::open(&format!(
        r#"{{"backend":"disk","root":"{root}","read_only":{read_only}}}"#
    ))?;

    // 3. Log to stderr. stdout carries only protocol messages.
    eprintln!("serving {vault}");

    // 4. Each line of stdin is one JSON-RPC message.
    let mut stdout = io::stdout().lock();
    for line in io::stdin().lock().split(b'\n') {
        let response = store.handle(&String::from_utf8_lossy(&line?))?;
        // 5. Answer with one line, unless it was a notification.
        if let Some(response) = response {
            writeln!(stdout, "{response}")?;
            stdout.flush()?;
        }
    }
    Ok(())
}
