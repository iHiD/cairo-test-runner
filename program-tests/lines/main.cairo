use crate::maze::*;

#[derive(Drop)]
struct Food {
    portions: u32,
}

#[generate_trait]
impl FoodImpl of FoodTrait {
    fn eat(self: Food) -> u32 {
        self.portions
    }
}

fn walk(steps: u32) -> u32 {
    let mut done = 0;
    while done < steps {
        move();
        done += 1;
    }
    done
}

#[executable]
fn main() {
    let walked = walk(2);
    let mut path: Array<u32> = array![];
    path.append(walked);
    let food = Food { portions: 3 };
    food.eat();
    println!("Walked {}", walked);
}
