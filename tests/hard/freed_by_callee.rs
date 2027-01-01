// caught: compile
struct Enemy { hp: i64 }
fn retire(mut e: Box<Enemy>) { e.hp = 0; }
fn main() { let e = Box::new(Enemy { hp: 1 }); retire(e); println!("{}", e.hp); }
