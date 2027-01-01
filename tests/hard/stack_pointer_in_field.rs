// caught: compile
struct Enemy { hp: i64 }
struct Game<'a> { target: Option<&'a Enemy> }
fn aim(g: &mut Game) { let e = Enemy { hp: 9 }; g.target = Some(&e); }
fn main() { let mut g = Game { target: None }; aim(&mut g); println!("{}", g.target.unwrap().hp); }
