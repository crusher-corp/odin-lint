// caught: compile
use std::{sync::Mutex, thread};
static KILLS: Mutex<i64> = Mutex::new(0);
fn main() { let a = thread::spawn(|| *KILLS.lock().unwrap() += 1); let b = thread::spawn(|| KILLS += 1); a.join().unwrap(); b.join().unwrap(); }
