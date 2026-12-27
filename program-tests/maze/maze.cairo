//! Bring these functions into your code with `use crate::maze::*;`.
//! Each function has a twin that ends in `_at` and takes the line of the call.
//! The build writes the twin in place of each call in your code, so every call carries its line.

use crate::interop;

/// Moves the character one cell forward.
pub fn move() {
    move_at(0)
}

pub fn move_at(line: u32) {
    interop::exec("move", line, array![].span());
}

/// Turns the character 90 degrees to its left.
pub fn turn_left() {
    turn_left_at(0)
}

pub fn turn_left_at(line: u32) {
    interop::exec("turn_left", line, array![].span());
}

/// Turns the character 90 degrees to its right.
pub fn turn_right() {
    turn_right_at(0)
}

pub fn turn_right_at(line: u32) {
    interop::exec("turn_right", line, array![].span());
}

/// Says whether the cell ahead of the character is free.
pub fn can_move() -> bool {
    can_move_at(0)
}

pub fn can_move_at(line: u32) -> bool {
    interop::to_bool(interop::exec("can_move", line, array![].span()))
}

/// Says whether the cell to the character's left is free.
pub fn can_turn_left() -> bool {
    can_turn_left_at(0)
}

pub fn can_turn_left_at(line: u32) -> bool {
    interop::to_bool(interop::exec("can_turn_left", line, array![].span()))
}

/// Says whether the cell to the character's right is free.
pub fn can_turn_right() -> bool {
    can_turn_right_at(0)
}

pub fn can_turn_right_at(line: u32) -> bool {
    interop::to_bool(interop::exec("can_turn_right", line, array![].span()))
}
