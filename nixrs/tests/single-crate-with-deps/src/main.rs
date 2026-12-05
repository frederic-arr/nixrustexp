fn main() {
    let mut buffer = zmij::Buffer::new();
    let printed = buffer.format(1.234);
    println!("Hello from single-crate-with-deps example!");
    println!("{printed}");
}
