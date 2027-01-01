// caught: compile
use std::collections::HashMap;
fn learn(s: &mut HashMap<i64, i64>) { for i in 1..500 { s.insert(i, i); } }
fn main() { let mut s = HashMap::from([(0, 7)]); let mine = &s[&0]; learn(&mut s); println!("{}", mine); }
