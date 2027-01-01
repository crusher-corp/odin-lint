// caught: compile
struct Enemy { hp: i64 }
fn armed(e: &mut Enemy) -> &mut Enemy { e.hp += 1; e }
fn make_enemy<'a>() -> &'a mut Enemy { let mut e = Enemy { hp: 9 }; armed(&mut e) }
fn main() { println!("{}", make_enemy().hp); }
