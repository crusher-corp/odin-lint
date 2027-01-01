// caught: compile
struct Enemy { hp: i64 }
struct Game<'a> { enemies: Vec<Enemy>, target: Option<&'a Enemy> }
fn main() { let mut g = Game { enemies: vec![Enemy { hp: 5 }], target: None }; g.target = Some(&g.enemies[0]); for i in 0..100 { g.enemies.push(Enemy { hp: i }); } println!("{}", g.target.unwrap().hp); }
