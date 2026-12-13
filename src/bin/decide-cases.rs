//! Read case lines on stdin (io::parse_case) and print, per case, one 0/1 per ticket.

use std::io::{BufRead, Write};

fn main() {
    let stdout = std::io::stdout();
    let mut out = std::io::BufWriter::new(stdout.lock());
    for line in std::io::stdin().lock().lines() {
        let line = line.expect("stdin");
        let (records, machine, now, last) =
            heavy_queue::io::parse_case(&line).unwrap_or_else(|e| panic!("{e}"));
        let answers: Vec<&str> = heavy_queue::io::decide_all(&records, machine, now, last)
            .into_iter()
            .map(|start| if start { "1" } else { "0" })
            .collect();
        writeln!(out, "{}", answers.join(" ")).expect("stdout");
    }
}
