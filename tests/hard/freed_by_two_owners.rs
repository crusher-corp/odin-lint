// caught: compile
struct Enemy { hp: i64 }
struct Squad { leader: Box<Enemy> }
fn main() { let e = Box::new(Enemy { hp: 1 }); let a = Squad { leader: e }; let b = Squad { leader: e }; println!("{}", a.leader.hp + b.leader.hp); }
