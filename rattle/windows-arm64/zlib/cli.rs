//! Native stdin and stdout for the generated filters.
use std::io::{self, Read, Write};

pub const CALL_FAILED: u8 = 1;
#[allow(dead_code)]
pub const INVALID: u8 = 2;

pub fn read_input() -> Option<Vec<u8>> {
    let mut buffer = Vec::new();
    io::stdin().lock().read_to_end(&mut buffer).ok()?;
    Some(buffer)
}

pub fn write_output(output: &[u8]) -> u8 {
    let mut out = io::stdout().lock();
    match out.write_all(output).and_then(|_| out.flush()) {
        Ok(()) => 0,
        Err(_) => CALL_FAILED,
    }
}
