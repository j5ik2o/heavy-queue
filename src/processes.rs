//! Processes, as check_pr_queue_rules.py reads them from ps: which ticket of an older copy runs
//! (it writes no started marker), and which cargo or rustc run outside the queue.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::process::Command;

use crate::tickets::TicketFile;

const UNQUEUED_NAMES: [&str; 2] = ["cargo", "rustc"];
/// What a queue process starts by itself while it waits; such a child is not its command.
const HELPER_NAMES: [&str; 3] = ["ps", "git", "lsof"];

/// Parent pid, executable name, elapsed seconds since start, and cumulative CPU seconds.
#[derive(Clone, Debug, PartialEq)]
pub struct Process {
    pub parent: i64,
    pub name: String,
    pub elapsed: Option<f64>,
    pub cpu: Option<f64>,
}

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

/// ps time (cputime), [[dd-]hh:]mm:ss[.cc] (covers both BSD ps on macOS and procps ps on Linux).
pub fn cpu_seconds(raw: &str) -> Option<f64> {
    let (days, clock) = raw.rsplit_once('-').unwrap_or(("", raw));
    let digits = |s: &str| {
        (!s.is_empty() && s.bytes().all(|b| b.is_ascii_digit()))
            .then(|| s.parse::<u64>().ok())
            .flatten()
    };
    let whole_days = if days.is_empty() { 0 } else { digits(days)? };
    let mut parts: Vec<&str> = clock.split(':').collect();
    if !(2..=3).contains(&parts.len()) {
        return None;
    }
    let last = parts.pop()?;
    let (sec_str, frac) = match last.split_once('.') {
        Some((s, f)) => {
            if f.is_empty() || !f.bytes().all(|b| b.is_ascii_digit()) {
                return None;
            }
            let frac_val: f64 = format!("0.{f}").parse().ok()?;
            (s, frac_val)
        }
        None => (last, 0.0),
    };
    let sec = digits(sec_str)?;
    let mut acc: u64 = 0;
    for part in parts {
        acc = acc * 60 + digits(part)?;
    }
    let total_whole = whole_days * 86400 + acc * 60 + sec;
    Some(total_whole as f64 + frac)
}

/// `line.split(None, 4)` when it gives five fields.
fn split_fields(line: &str) -> Option<[&str; 5]> {
    let mut rest = line.trim_start();
    let mut fields = [""; 5];
    for field in fields.iter_mut().take(4) {
        let end = rest.find(char::is_whitespace)?;
        *field = &rest[..end];
        rest = rest[end..].trim_start();
    }
    (!rest.is_empty()).then(|| {
        fields[4] = rest;
        fields
    })
}

/// The lines of ps -o pid=,ppid=,etime=,time=,comm=.
pub fn parse_processes(listing: &str) -> BTreeMap<i64, Process> {
    let mut table = BTreeMap::new();
    for line in listing.lines() {
        let Some([pid, parent, etime, cputime, command]) = split_fields(line) else {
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
        table.insert(
            pid,
            Process {
                parent,
                name,
                elapsed: elapsed_seconds(etime),
                cpu: cpu_seconds(cputime),
            },
        );
    }
    table
}

/// Parse `utime + stime + cutime + cstime` (in seconds at 100 Hz) from Linux `/proc/<pid>/stat`.
/// Includes reaped children's CPU time so short-lived child processes are counted between samples.
pub fn parse_proc_stat_cpu(stat: &str) -> Option<f64> {
    let after_comm = stat.rsplit_once(')')?.1;
    let fields: Vec<&str> = after_comm.split_whitespace().collect();
    // After ')': field 0 is state (#3), 11..=14 are utime (#14), stime (#15), cutime (#16), cstime (#17).
    let ticks: u64 = fields
        .get(11..=14)?
        .iter()
        .map(|f| f.parse::<u64>().ok())
        .collect::<Option<Vec<u64>>>()?
        .into_iter()
        .sum();
    Some(ticks as f64 / 100.0)
}

fn proc_stat_cpu(pid: i64) -> Option<f64> {
    let stat = std::fs::read_to_string(format!("/proc/{pid}/stat")).ok()?;
    parse_proc_stat_cpu(&stat)
}

pub fn process_table() -> BTreeMap<i64, Process> {
    let mut table = Command::new("ps")
        .args(["-A", "-o", "pid=,ppid=,etime=,time=,comm="])
        .output()
        .ok()
        .filter(|out| out.status.success())
        .map(|out| parse_processes(&String::from_utf8_lossy(&out.stdout)))
        .unwrap_or_default();
    if std::path::Path::new("/proc/self/stat").exists() {
        for (&pid, proc) in &mut table {
            if let Some(cpu) = proc_stat_cpu(pid) {
                proc.cpu = Some(cpu);
            }
        }
    }
    table
}

/// Each process that runs a child other than the queue's helpers, and when its oldest such
/// child began.
pub fn command_starts(table: &BTreeMap<i64, Process>, now: f64) -> HashMap<i64, Option<f64>> {
    let mut starts: HashMap<i64, Option<f64>> = HashMap::new();
    for p in table.values() {
        if HELPER_NAMES.contains(&p.name.as_str()) {
            continue;
        }
        let began = p.elapsed.map(|e| now - e);
        let known = starts.get(&p.parent).copied().unwrap_or(began);
        starts.insert(
            p.parent,
            match (began, known) {
                (Some(a), Some(b)) => Some(a.min(b)),
                _ => None,
            },
        );
    }
    starts
}

/// Cumulative CPU seconds per descendant pid of `owner_pid` (excluding `owner_pid` itself).
/// Descendants in `waiting_owners` (nested waiting tickets) and their helper children are counted
/// as 0 CPU so a nested queue waiter's polling loop never masks a stall.
/// Returns `None` when `owner_pid` has no descendants in `table`.
pub fn descendant_cpu(
    table: &BTreeMap<i64, Process>,
    owner_pid: i64,
    waiting_owners: &HashSet<i64>,
) -> Option<HashMap<i64, f64>> {
    let mut children_of: HashMap<i64, Vec<i64>> = HashMap::new();
    for (&pid, proc) in table {
        children_of.entry(proc.parent).or_default().push(pid);
    }
    let mut stack: Vec<(i64, bool)> = children_of
        .remove(&owner_pid)?
        .into_iter()
        .map(|pid| (pid, false))
        .collect();
    let mut seen = HashSet::from([owner_pid]);
    let mut result = HashMap::new();
    while let Some((pid, under_waiter)) = stack.pop() {
        if !seen.insert(pid) {
            continue;
        }
        let is_waiter = waiting_owners.contains(&pid);
        if let Some(proc) = table.get(&pid) {
            let masked = is_waiter || (under_waiter && HELPER_NAMES.contains(&proc.name.as_str()));
            if masked {
                result.insert(pid, 0.0);
            } else if let Some(cpu) = proc.cpu {
                result.insert(pid, cpu);
            }
        }
        if let Some(kids) = children_of.remove(&pid) {
            stack.extend(kids.into_iter().map(|kid| (kid, is_waiter)));
        }
    }
    (!result.is_empty()).then_some(result)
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
            .is_some_and(|p| UNQUEUED_NAMES.contains(&p.name.as_str()))
    };
    let mut found = Vec::new();
    for (&pid, process) in table {
        if !heavy(pid) || heavy(process.parent) {
            continue;
        }
        let (mut ancestor, mut seen) = (process.parent, HashSet::new());
        while ancestor > 1 && !owners.contains(&ancestor) && seen.insert(ancestor) {
            ancestor = table.get(&ancestor).map_or(0, |p| p.parent);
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
            "  10     1  01-02:03:04 0:12.34 /usr/bin/cargo\n 11 10 05:06 00:01:02 (rustc)\n12 x 00:01 0:00.00 ps\n",
        );
        assert_eq!(
            table[&10],
            Process {
                parent: 1,
                name: "cargo".into(),
                elapsed: Some(93784.0),
                cpu: Some(12.34),
            }
        );
        assert_eq!(
            table[&11],
            Process {
                parent: 10,
                name: "rustc".into(),
                elapsed: Some(306.0),
                cpu: Some(62.0),
            }
        );
        assert!(!table.contains_key(&12));
        assert_eq!(unqueued(&table, &HashSet::new()), vec![10]);
        assert_eq!(elapsed_seconds("1:2:3:4"), None);
    }

    #[test]
    fn cpu_seconds_parses_bsd_and_procps_formats() {
        assert_eq!(cpu_seconds("0:00.07"), Some(0.07));
        assert_eq!(cpu_seconds("155:14.89"), Some(155.0 * 60.0 + 14.89));
        assert_eq!(cpu_seconds("00:00:00"), Some(0.0));
        assert_eq!(cpu_seconds("01:02:03"), Some(3723.0));
        assert_eq!(cpu_seconds("2-01:02:03"), Some(2.0 * 86400.0 + 3723.0));
        assert_eq!(cpu_seconds("1:2:3:4"), None);
        assert_eq!(cpu_seconds("0:00."), None);
        assert_eq!(cpu_seconds("abc"), None);
    }

    #[test]
    fn descendant_cpu_collects_entire_child_tree_excluding_owner() {
        let table = parse_processes(
            "100 1 05:00 0:10.00 python3\n\
             101 100 04:00 0:01.50 sh\n\
             102 101 03:00 0:02.25 sleep\n\
             200 1 05:00 0:50.00 other\n",
        );
        let cpu = descendant_cpu(&table, 100, &HashSet::new()).unwrap();
        assert_eq!(cpu.get(&100), None);
        assert_eq!(cpu.get(&101), Some(&1.50));
        assert_eq!(cpu.get(&102), Some(&2.25));
        assert_eq!(cpu.get(&200), None);
        assert_eq!(descendant_cpu(&table, 200, &HashSet::new()), None);
    }

    #[test]
    fn descendant_cpu_masks_nested_waiting_ticket_owners() {
        let table = parse_processes(
            "100 1 05:00 0:00.10 python3\n\
             101 100 04:00 0:05.00 python3\n\
             102 101 00:01 0:00.50 ps\n",
        );
        let waiting = HashSet::from([101]);
        let cpu = descendant_cpu(&table, 100, &waiting).unwrap();
        assert_eq!(cpu.get(&101), Some(&0.0));
        assert_eq!(cpu.get(&102), Some(&0.0));
    }

    #[test]
    fn parse_proc_stat_cpu_includes_reaped_children_and_handles_parens_in_comm() {
        let stat = "1234 (my (prog) 1) S 1 1 1 0 -1 4194304 0 0 0 0 120 30 250 50 20 0 1 0 100";
        assert_eq!(parse_proc_stat_cpu(stat), Some(4.5));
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
        let table = parse_processes("20 1 01:00 0:00.10 python3\n21 20 00:05 0:00.01 ps\n22 20 00:03 0:00.01 git\n23 1 02:00 0:00.20 python3\n24 23 00:10 0:01.00 cargo\n");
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
