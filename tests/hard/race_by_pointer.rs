// caught: compile
use std::thread;
fn main() { let mut kills = 0i64; thread::scope(|s| { s.spawn(|| for _ in 0..5_000_000 { kills += 1; }); for _ in 0..5_000_000 { kills += 1; } }); println!("{}", kills); }
