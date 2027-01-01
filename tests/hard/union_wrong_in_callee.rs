// caught: compile
enum Event { Hit(i64), Miss }
fn damage_of(e: Event) -> i64 { let Event::Hit(d) = e; d }
fn main() { println!("{}", damage_of(Event::Hit(1)) + damage_of(Event::Miss)); }
