//! Processes, as check_pr_queue_rules.py reads them from ps: which ticket of an older copy runs
//! (it writes no started marker), and which cargo or rustc run outside the queue.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::process::Command;

use crate::tickets::TicketFile;

const UNQUEUED_NAMES: [&str; 2] = ["cargo", "rustc"];
/// What a queue process starts by itself while it waits; such a child is not its command.
const HELPER_NAMES: [&str; 3] = ["ps", "git", "lsof"];

/// Parent pid, executable name, and seconds since it began.
pub type Process = (i64, String, Option<f64>);

/// ps etime, [[dd-]hh:]mm:ss.
pub fn elapsed_seconds(raw: &str) -> Option<f64> {
    let (days, clock) = raw.rsplit_once('-').unwrap_or(("", raw));
    let digits = |s: &str| {
        (!s.is_empty() && s.bytes().all(|b| b.is_ascii_digit()))
            .then(|| s.parse::<u64>().ok())
            .flatten()
    };
    let whole_days = if days.is_empty() { 0 } else { digits(days)? };
    let parts: Vec<u64> = clock.split(':').map(digits).collect::<Option<_>>()?;
    if !(2..=3).contains(&parts.len()) {
        return None;
    }
    Some((whole_days * 86400 + parts.iter().fold(0, |acc, part| acc * 60 + part)) as f64)
}

/// `line.split(None, 3)` when it gives four fields.
fn split_fields(line: &str) -> Option<[&str; 4]> {
    let mut rest = line.trim_start();
    let mut fields = [""; 4];
    for field in fields.iter_mut().take(3) {
        let end = rest.find(char::is_whitespace)?;
        *field = &rest[..end];
        rest = rest[end..].trim_start();
    }
    (!rest.is_empty()).then(|| {
        fields[3] = rest;
        fields
    })
}

/// The lines of ps -o pid=,ppid=,etime=,comm=.
pub fn parse_processes(listing: &str) -> BTreeMap<i64, Process> {
    let mut table = BTreeMap::new();
    for line in listing.lines() {
        let Some([pid, parent, etime, command]) = split_fields(line) else {
            continue;
        };
        let ascii = |s: &str| s.bytes().all(|b| b.is_ascii_digit());
        if !ascii(pid) || !ascii(parent) {
            continue;
        }
        let (Ok(pid), Ok(parent)) = (pid.parse::<i64>(), parent.parse::<i64>()) else {
            continue;
        };
        let command = command.trim();
        let bare = command.strip_prefix('(').unwrap_or(command);
        let bare = bare.strip_suffix(')').unwrap_or(bare);
        let name = bare.rsplit('/').next().unwrap_or(bare).to_string();
        table.insert(pid, (parent, name, elapsed_seconds(etime)));
    }
    table
}

pub fn process_table() -> BTreeMap<i64, Process> {
    Command::new("ps")
        .args(["-A", "-o", "pid=,ppid=,etime=,comm="])
        .output()
        .ok()
        .filter(|out| out.status.success())
        .map(|out| parse_processes(&String::from_utf8_lossy(&out.stdout)))
        .unwrap_or_default()
}

/// Each process that runs a child other than the queue's helpers, and when its oldest such
/// child began.
pub fn command_starts(table: &BTreeMap<i64, Process>, now: f64) -> HashMap<i64, Option<f64>> {
    let mut starts: HashMap<i64, Option<f64>> = HashMap::new();
    for (parent, name, elapsed) in table.values() {
        if HELPER_NAMES.contains(&name.as_str()) {
            continue;
        }
        let began = elapsed.map(|e| now - e);
        let known = starts.get(parent).copied().unwrap_or(began);
        starts.insert(
            *parent,
            match (began, known) {
                (Some(a), Some(b)) => Some(a.min(b)),
                _ => None,
            },
        );
    }
    starts
}

/// An older copy writes no marker, so its ticket counts as started while its owner runs a child.
pub fn with_running_owners(
    tickets: Vec<TicketFile>,
    starts: &HashMap<i64, Option<f64>>,
) -> Vec<TicketFile> {
    tickets
        .into_iter()
        .map(|t| match starts.get(&t.pid) {
            Some(began) if t.repo.is_none() && !t.started => TicketFile {
                started: true,
                began: *began,
                ..t
            },
            _ => t,
        })
        .collect()
}

/// The outermost cargo/rustc pids that no ticket owner started.
pub fn unqueued(table: &BTreeMap<i64, Process>, owners: &HashSet<i64>) -> Vec<i64> {
    let heavy = |pid: i64| {
        table
            .get(&pid)
            .is_some_and(|p| UNQUEUED_NAMES.contains(&p.1.as_str()))
    };
    let mut found = Vec::new();
    for (&pid, process) in table {
        if !heavy(pid) || heavy(process.0) {
            continue;
        }
        let (mut ancestor, mut seen) = (process.0, HashSet::new());
        while ancestor > 1 && !owners.contains(&ancestor) && seen.insert(ancestor) {
            ancestor = table.get(&ancestor).map_or(0, |p| p.0);
        }
        if !owners.contains(&ancestor) {
            found.push(pid);
        }
    }
    found
}

pub fn working_directory(pid: i64) -> String {
    let proc = format!("/proc/{pid}/cwd");
    if let Ok(path) = std::fs::read_link(&proc) {
        return path.display().to_string();
    }
    Command::new("lsof")
        .args(["-a", "-p", &pid.to_string(), "-d", "cwd", "-Fn"])
        .output()
        .ok()
        .and_then(|out| {
            String::from_utf8_lossy(&out.stdout)
                .lines()
                .find_map(|l| l.strip_prefix('n').map(String::from))
        })
        .unwrap_or_else(|| "?".into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ps_lines_read_as_python_reads_them() {
        let table = parse_processes(
            "  10     1  01-02:03:04 /usr/bin/cargo\n 11 10 05:06 (rustc)\n12 x 00:01 ps\n",
        );
        assert_eq!(table[&10], (1, "cargo".into(), Some(93784.0)));
        assert_eq!(table[&11], (10, "rustc".into(), Some(306.0)));
        assert!(!table.contains_key(&12));
        assert_eq!(unqueued(&table, &HashSet::new()), vec![10]);
        assert_eq!(elapsed_seconds("1:2:3:4"), None);
    }

    fn ticket(pid: i64, repo: Option<&str>) -> TicketFile {
        TicketFile {
            name: format!("{pid}.ticket"),
            pid,
            worktree: "/w".into(),
            enqueued: 0.0,
            exclusive: false,
            requested: None,
            legacy: repo.is_none(),
            started: false,
            repo: repo.map(String::from),
            kind: None,
            began: None,
            priority: None,
            ages: false,
            decider: false,
            confirms: false,
        }
    }

    #[test]
    fn a_waiting_owners_helpers_are_not_its_command() {
        let table = parse_processes("20 1 01:00 python3\n21 20 00:05 ps\n22 20 00:03 git\n23 1 02:00 python3\n24 23 00:10 cargo\n");
        let starts = command_starts(&table, 1000.0);
        assert!(!starts.contains_key(&20));
        assert_eq!(starts[&23], Some(990.0));
    }

    #[test]
    fn only_an_older_copys_ticket_runs_by_its_owners_child() {
        let starts = HashMap::from([(30, Some(5.0)), (31, Some(6.0))]);
        let marked = with_running_owners(vec![ticket(30, None), ticket(31, Some("o/r"))], &starts);
        assert_eq!((marked[0].started, marked[0].began), (true, Some(5.0)));
        assert!(!marked[1].started);
    }
}
