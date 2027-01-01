// caught: compile
struct Enemy { hp: i64 }
fn main() { let all = vec![Box::new(Enemy { hp: 0 }), Box::new(Enemy { hp: 0 })]; for e in &all { if e.hp == 0 { drop(*e); } } for e in &all { println!("{}", e.hp); } }
