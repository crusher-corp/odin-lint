// caught: compile
struct Enemy { hp: i64 }
fn main() { let boss = Box::new(Enemy { hp: 1 }); let target = &boss; drop(boss); println!("{}", target.hp); }
