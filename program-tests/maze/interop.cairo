//! Passes each call from the library's functions to the caller and returns the reply.
//!
//! A Cairo program can't open a file. Under `scarb execute` it can ask Scarb's
//! `shell` oracle to run a command, so each call runs one command that writes
//! the call to the pipe in `INTEROP_CALLS` and reads one line from the pipe in
//! `INTEROP_REPLIES`.

/// Sends a call with the line of the student's code that made it, and returns the reply's value.
pub fn exec(name: ByteArray, line: u32, args: Span<ByteArray>) -> ByteArray {
    let mut call = format!("{}\t{}", name, line);
    for arg in args {
        call.append(@"\t");
        call.append(arg);
    }
    let (status, value) = match shell(send(call)) {
        Ok((0, reply)) => split(@reply),
        Ok((_, _)) => panic!("INTEROP_CALLS and INTEROP_REPLIES must name the two pipes."),
        Err(reason) => panic!("The call didn't reach the caller: {}", reason),
    };

    if status == "ok" {
        value
    } else if status == "done" {
        stop(0)
    } else {
        stop(1)
    }
}

pub fn to_bool(value: ByteArray) -> bool {
    value == "true"
}

pub fn to_number(value: ByteArray) -> i32 {
    let mut number: i32 = 0;
    let mut negative = false;
    let mut i = 0;
    while i != value.len() {
        let byte = value[i];
        if byte == '-' {
            negative = true;
        } else if byte >= '0' && byte <= '9' {
            number = number * 10 + (byte - '0').into();
        }
        i += 1;
    }
    if negative {
        -number
    } else {
        number
    }
}

pub fn from_bool(value: bool) -> ByteArray {
    if value {
        "true"
    } else {
        "false"
    }
}

// Cairo has no exit function. The test runner's script reads this panic as the
// exit code to end with, and nothing in Cairo can catch a panic.
fn stop(code: u8) -> ByteArray {
    panic!("exit {}", code)
}

// Passes the call on, and returns the command that reads its reply.
// A runner that reads the program's output builds with the feature `calls_on_stdout`.
// It passes each call to the engine in order with the program's own prints and events.
#[cfg(feature: 'calls_on_stdout')]
fn send(call: ByteArray) -> ByteArray {
    println!("#worlds#C\t{}", call);
    "head -n 1 $INTEROP_REPLIES"
}

#[cfg(not(feature: 'calls_on_stdout'))]
fn send(call: ByteArray) -> ByteArray {
    format!("echo {} > $INTEROP_CALLS && head -n 1 $INTEROP_REPLIES", quote(@call))
}

// Runs one command line with Scarb's `shell` oracle, and returns its exit code and what it printed.
#[feature("corelib-internal-use")]
fn shell(command: ByteArray) -> Result<(i32, ByteArray), ByteArray> {
    let mut input: Array<felt252> = array![];
    let connection: ByteArray = "shell:";
    let selector: ByteArray = "exec";
    connection.serialize(ref input);
    selector.serialize(ref input);
    command.serialize(ref input);

    let mut output = core::starknet::testing::cheatcode::<'oracle_invoke'>(input.span());
    match Serde::deserialize(ref output) {
        Some(result) => result,
        None => Err("the oracle's reply couldn't be read"),
    }
}

// Puts the text in single quotes for the oracle's shell, which reads everything inside them as it is.
#[cfg(not(feature: 'calls_on_stdout'))]
fn quote(text: @ByteArray) -> ByteArray {
    let mut quoted: ByteArray = "'";
    let mut i = 0;
    while i != text.len() {
        let byte = text[i];
        if byte == '\'' {
            quoted.append(@"'\"'\"'");
        } else {
            quoted.append_byte(byte);
        }
        i += 1;
    }
    quoted.append(@"'");
    quoted
}

// Splits a reply such as "ok\ttrue\n" into its status and its value.
fn split(reply: @ByteArray) -> (ByteArray, ByteArray) {
    let mut status: ByteArray = "";
    let mut value: ByteArray = "";
    let mut in_value = false;
    let mut i = 0;
    while i != reply.len() {
        let byte = reply[i];
        if byte == '\n' {
            break;
        }
        if in_value {
            value.append_byte(byte);
        } else if byte == '\t' {
            in_value = true;
        } else {
            status.append_byte(byte);
        }
        i += 1;
    }
    (status, value)
}
