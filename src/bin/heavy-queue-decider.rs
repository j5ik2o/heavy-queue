//! heavy-queue-decider run [--idle-exit <seconds>] | status | pass
//!
//! `run` alone is the resident decider (the LaunchAgent's); with --idle-exit it is an on-demand
//! one that a waiting run starts, and gives way to a resident. `pass` judges once (tests).
//!
//! The queue directory and the limit file come from the same variables as heavy-queue's.

use std::collections::HashMap;
use std::time::Duration;

use heavy_queue::decider::{self, Queue};

fn main() {
    let env: HashMap<String, String> = std::env::vars().collect();
    let queue = Queue::from_env(&env);
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.first().map(String::as_str) {
        Some("run") => {
            let idle = args
                .iter()
                .position(|a| a == "--idle-exit")
                .and_then(|i| args.get(i + 1))
                .and_then(|s| s.parse().ok());
            let mode = idle.map_or(decider::Mode::Resident, |s| decider::Mode::OnDemand {
                idle: Duration::from_secs(s),
            });
            if let Err(e) = decider::run(&queue, mode) {
                eprintln!("heavy-queue-decider: {e}");
                std::process::exit(1);
            }
        }
        Some("status") => println!("{}", decider::status(&queue)),
        Some("pass") => match decider::Decider::default().pass(&queue) {
            Ok(pass) => pass.granted.iter().for_each(|name| println!("{name}")),
            Err(e) => {
                eprintln!("heavy-queue-decider: {e}");
                std::process::exit(1);
            }
        },
        _ => {
            eprintln!("usage: heavy-queue-decider run [--idle-exit <seconds>] | status | pass");
            std::process::exit(2);
        }
    }
}
