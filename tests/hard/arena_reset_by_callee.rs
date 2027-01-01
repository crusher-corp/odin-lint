// caught: compile
fn end_frame(a: &mut Vec<String>) { a.clear(); }
fn main() { let mut arena = vec![format!("enemy {}", 7)]; let name = &arena[0]; end_frame(&mut arena); println!("{}", name); }
