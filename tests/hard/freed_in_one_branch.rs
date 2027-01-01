// caught: compile
struct Enemy { hp: i64 }
fn main() { let mut e = Box::new(Enemy { hp: 1 }); if std::env::args().count() > 0 { drop(e); } e.hp = 3; println!("{}", e.hp); }
