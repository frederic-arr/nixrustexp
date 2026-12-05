fn main() {
    println!("{}", examplelib::greet("example-crate"));
    println!("Hello from example-crate!");

    let john = serde_json::json!({
        "name": "John Doe",
        "age": 43,
        "phones": [
            "+44 1234567",
            "+44 2345678"
        ]
    });

    dbg!(john);

    // #[deny(clippy::unwrap_used)]
    // Result::Err("test").unwrap()
}
