// caught: compile
struct Enemy { hp: i64 }
struct World { enemies: Vec<Enemy> }
fn spawn(w: &mut World) { for i in 0..100 { w.enemies.push(Enemy { hp: i }); } }
fn main() { let mut w = World { enemies: vec![Enemy { hp: 5 }] }; let first = &w.enemies[0]; spawn(&mut w); println!("{}", first.hp); }
