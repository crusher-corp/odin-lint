// caught: compile
struct Enemy { hp: i64 }
struct World { enemies: Vec<Enemy> }
fn find(w: &World, hp: i64) -> Option<&Enemy> { w.enemies.iter().find(|e| e.hp == hp) }
fn strongest(w: &World) -> Option<&Enemy> { find(w, 100) }
fn main() { let w = World { enemies: vec![] }; println!("{}", strongest(&w).hp); }
