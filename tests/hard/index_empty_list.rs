// caught: run
fn largest(xs: &[i64]) -> i64 { let mut most = xs[0]; for &x in xs { most = most.max(x); } most }
fn main() { let none: Vec<i64> = vec![]; println!("{}", largest(&none)); }
