use crate::maze::*;

#[executable]
fn main() {
    loop {
        move();
    }
    println!("Never printed");
}
