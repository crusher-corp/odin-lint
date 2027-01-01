// caught: compile
struct Node { value: i64, next: Option<Box<Node>> }
fn second(n: &Node) -> i64 { n.next.value }
fn main() { let n = Node { value: 1, next: None }; println!("{} {}", n.value, second(&n)); }
