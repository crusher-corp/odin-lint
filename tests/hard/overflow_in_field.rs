// caught: run
struct Player { hp: u8 }
fn heal(p: &mut Player, by: u8) { p.hp += by; }
fn main() { let mut p = Player { hp: 200 }; heal(&mut p, 100); println!("{}", p.hp); }
