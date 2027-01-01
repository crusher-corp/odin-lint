// caught: compile
struct Enemy { hp: i64 }
struct World { enemies: Vec<Enemy> }
fn spawn(w: &mut World) { for i in 0..100 { w.enemies.push(Enemy { hp: i }); } }
fn weakest(w: &World) -> &Enemy { w.enemies.iter().min_by_key(|e| e.hp).unwrap() }
fn main() { let mut w = World { enemies: vec![Enemy { hp: 5 }] }; let e = weakest(&w); spawn(&mut w); println!("{}", e.hp); }
