//! heavy-queue: the decision of which ticket may start (`decide`, proved in lean/), and the
//! resident decider that applies it to the queue's files.

// `decide` keeps the `match` and `while` shapes that Aeneas translates.
#[allow(
    clippy::single_match,
    clippy::collapsible_match,
    clippy::collapsible_if
)]
pub mod decide;
pub mod decider;
pub mod io;
pub mod json;
pub mod processes;
pub mod stall;
pub mod tickets;
