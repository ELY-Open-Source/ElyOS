//! The JSON lines a bridge exchanges with the desktop shell: commands on its stdin, answers on its stdout.
use std::io::{BufRead, Write};

use log::error;
use serde_json::Value;
use tokio::sync::mpsc::{UnboundedReceiver, unbounded_channel};

/// The lines of stdin; the channel ends when stdin does.
pub fn read() -> UnboundedReceiver<String> {
    let (sender, lines) = unbounded_channel();
    std::thread::spawn(move || {
        for line in std::io::stdin().lock().lines() {
            match line {
                Ok(line) => {
                    if sender.send(line).is_err() {
                        return;
                    }
                }
                Err(e) => {
                    error!("reading stdin: {e}");
                    return;
                }
            }
        }
    });
    lines
}

pub fn print(line: &Value) -> Result<(), std::io::Error> {
    let mut out = std::io::stdout().lock();
    serde_json::to_writer(&mut out, line)?;
    out.write_all(b"\n")?;
    out.flush()
}
