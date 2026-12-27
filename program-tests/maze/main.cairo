use crate::maze::*;

#[executable]
fn main() {
    move();
    if can_move() {
        turn_left();
    }
    println!("Finished");
}
