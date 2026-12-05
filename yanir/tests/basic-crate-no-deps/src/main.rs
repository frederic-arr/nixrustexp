// #![deny(clippy::eq_op)]

fn main() {
    // 1 == 1;
    println!("Hello, world!");
}


#[cfg(test)]
mod tests {
    #[test]
    fn basic() {
        panic!("aa");
    }
}