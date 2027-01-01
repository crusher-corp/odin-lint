// caught: run
fn average(xs: &[i64]) -> i64 { let mut sum = 0; for x in xs { sum += x; } sum / xs.len() as i64 }
fn main() { let none: Vec<i64> = vec![]; println!("{}", average(&none)); }
