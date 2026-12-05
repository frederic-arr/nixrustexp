pub fn greet(name: &str) -> String {
    format!("Hello from library, {name}!")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn greets() {
        assert!(greet("x").contains("Hello from library, x!"));
    }
}
