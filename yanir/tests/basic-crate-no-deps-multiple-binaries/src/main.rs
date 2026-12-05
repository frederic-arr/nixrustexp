[cfg(any(
    all(feature = "alice", feature = "bob"),
))]
compile_error!("Enable exactly one name");

#[cfg(not(any(
    feature = "alice",
    feature = "bob",
)))]
compile_error!("You must enable one name");

#[cfg(feature = "alice")]
mod alice;

#[cfg(feature = "bob")]
mod bob;

#[cfg(feature = "alice")]
use alice::*;

#[cfg(feature = "bob")]
use bob::*;

fn main() {
    println!("Hello, world!");
    hello();
}
