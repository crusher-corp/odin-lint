// caught: hangs
use std::sync::Mutex;
static KILLS: Mutex<i64> = Mutex::new(0);
fn score() { *KILLS.lock().unwrap() += 1; }
fn main() { let held = KILLS.lock().unwrap(); score(); println!("{}", *held); }
