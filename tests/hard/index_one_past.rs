// caught: run
fn is_sorted(xs: &[i64]) -> bool { for i in 0..xs.len() { if xs[i] > xs[i + 1] { return false; } } true }
fn main() { println!("{}", is_sorted(&[1, 2, 3])); }
