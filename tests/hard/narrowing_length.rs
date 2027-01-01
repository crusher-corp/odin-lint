// caught: none
fn write_name(out: &mut [u8], name: &[u8]) { out[0] = name.len() as u8; out[1..1 + name.len()].copy_from_slice(name); }
fn main() { let mut out = [0u8; 400]; write_name(&mut out, &[0u8; 300]); println!("{}", out[0]); }
