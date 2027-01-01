// caught: compile
struct Enemy { hp: i64 }
struct World { enemies: Vec<Enemy> }
fn world_destroy(w: World) { drop(w); }
fn main() { let w = World { enemies: vec![Enemy { hp: 5 }] }; let alive = &w.enemies[..]; world_destroy(w); println!("{}", alive[0].hp); }
