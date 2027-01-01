// caught: compile
use std::thread;
static mut KILLS: i64 = 0;
fn score() { KILLS += 1; }
fn main() { let a = thread::spawn(|| score()); let b = thread::spawn(|| score()); a.join().unwrap(); b.join().unwrap(); }
