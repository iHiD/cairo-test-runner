//! The tracer that the traced copy of main.cairo calls.
//!
//! Cairo has no state that outlives a function, so each call prints one line that starts
//! with `#worlds#`, and `bin/run-program.sh` keeps the state: the current line, the
//! frames and the limit on lines. Prints reach the runner in order with the world's calls,
//! because the interop layer sends each call through the program's output too.

use core::fmt::{Debug, Formatter};

const MAX_VALUE_LENGTH: usize = 100;

pub trait Show<T> {
    fn show(value: @T) -> ByteArray;
}

impl ShowDebug<T, +Debug<T>> of Show<T> {
    fn show(value: @T) -> ByteArray {
        let mut formatter: Formatter = Default::default();
        match Debug::fmt(value, ref formatter) {
            Ok(()) => formatter.buffer,
            Err(_) => "<value>",
        }
    }
}

impl ShowOther<T, -Debug<T>> of Show<T> {
    fn show(value: @T) -> ByteArray {
        "<value>"
    }
}

pub fn line(line: u32, function: u32) {
    send(format!("L\t{}\t{}", line, function));
}

pub fn changed<T, impl S: Show<T>>(line: u32, name: ByteArray, value: @T) {
    send(format!("V\t{}\t{}\t{}", line, name, escape(@S::show(value))));
}

// Sent after a statement that may have changed the variable. The runner sends it if it did.
pub fn touched<T, impl S: Show<T>>(line: u32, name: ByteArray, value: @T) {
    send(format!("M\t{}\t{}\t{}", line, name, escape(@S::show(value))));
}

pub fn enter(function: u32, name: ByteArray, line: u32) {
    send(format!("E\t{}\t{}\t{}", function, name, line));
}

pub fn leave(function: u32) {
    send(format!("R\t{}", function));
}

fn send(event: ByteArray) {
    println!("#worlds#{}", event);
}

// Writes a tab, a new line, a carriage return and a backslash as `\t`, `\n`, `\r` and `\\`,
// and cuts the text to MAX_VALUE_LENGTH bytes.
fn escape(text: @ByteArray) -> ByteArray {
    let mut escaped: ByteArray = "";
    let mut i = 0;
    let length = if text.len() > MAX_VALUE_LENGTH {
        MAX_VALUE_LENGTH
    } else {
        text.len()
    };
    while i != length {
        let byte = text[i];
        if byte == '\t' {
            escaped.append(@"\\t");
        } else if byte == '\n' {
            escaped.append(@"\\n");
        } else if byte == '\r' {
            escaped.append(@"\\r");
        } else if byte == '\\' {
            escaped.append(@"\\\\");
        } else {
            escaped.append_byte(byte);
        }
        i += 1;
    }
    escaped
}
