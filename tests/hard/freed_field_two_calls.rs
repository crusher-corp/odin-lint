// caught: compile
struct Enemy { hp: i64 }
struct Level { boss: Box<Enemy> }
fn kill_boss(l: &mut Level) { drop(l.boss); }
fn hurt_boss(l: &mut Level) { l.boss.hp -= 1; }
fn main() { let mut l = Level { boss: Box::new(Enemy { hp: 1 }) }; kill_boss(&mut l); hurt_boss(&mut l); }
