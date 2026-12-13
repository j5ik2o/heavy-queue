//! Stall detection for running tickets whose child processes consume virtually no CPU.
//!
//! Pure state machine (`StallTracker`) plus atomic `.decider.stalled` persistence and
//! non-blocking, shell-free notification hook execution. Never kills any ticket or child.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

use crate::json::{self, Object, Value};
use crate::processes::{self, Process};
use crate::tickets::TicketFile;

pub const STALLED_STATE: &str = ".decider.stalled";
pub const DEFAULT_STALL_SECONDS: f64 = 900.0;
pub const DEFAULT_STALL_CPU_SECONDS: f64 = 0.5;
const NOTIFY_TIMEOUT: Duration = Duration::from_secs(10);

#[derive(Clone, Debug, PartialEq)]
pub struct StallConfig {
    /// `None` disables stall detection (e.g. `HEAVY_QUEUE_STALL_SECONDS=0`).
    pub threshold: Option<Duration>,
    /// Cumulative child CPU delta (in seconds) at or below which a ticket is considered inactive.
    pub cpu_threshold: f64,
    /// Optional argv for a notification hook executed directly without a shell.
    pub notify_cmd: Option<Vec<String>>,
}

impl Default for StallConfig {
    fn default() -> Self {
        Self {
            threshold: Some(Duration::from_secs_f64(DEFAULT_STALL_SECONDS)),
            cpu_threshold: DEFAULT_STALL_CPU_SECONDS,
            notify_cmd: None,
        }
    }
}

impl StallConfig {
    pub fn from_env(env: &HashMap<String, String>) -> Self {
        let threshold = match env.get("HEAVY_QUEUE_STALL_SECONDS").map(|s| s.trim()) {
            None | Some("") => Some(Duration::from_secs_f64(DEFAULT_STALL_SECONDS)),
            Some(raw) => match raw.parse::<f64>() {
                Ok(0.0) => None,
                Ok(v) if v > 0.0 => Duration::try_from_secs_f64(v)
                    .ok()
                    .or_else(|| Some(Duration::from_secs_f64(DEFAULT_STALL_SECONDS))),
                _ => Some(Duration::from_secs_f64(DEFAULT_STALL_SECONDS)),
            },
        };
        let cpu_threshold = match env.get("HEAVY_QUEUE_STALL_CPU_SECONDS").map(|s| s.trim()) {
            Some(raw) if !raw.is_empty() => raw
                .parse::<f64>()
                .ok()
                .filter(|v| v.is_finite() && *v >= 0.0)
                .unwrap_or(DEFAULT_STALL_CPU_SECONDS),
            _ => DEFAULT_STALL_CPU_SECONDS,
        };
        let notify_cmd = env
            .get("HEAVY_QUEUE_STALL_NOTIFY_CMD")
            .and_then(|raw| parse_notify_cmd(raw));
        Self {
            threshold,
            cpu_threshold,
            notify_cmd,
        }
    }
}

/// Parse a notification command into argv without invoking a shell.
/// If the trimmed string names an existing file, run it directly (supports spaces in path);
/// otherwise split on ASCII whitespace.
pub fn parse_notify_cmd(raw: &str) -> Option<Vec<String>> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    if Path::new(trimmed).is_file() {
        return Some(vec![trimmed.to_string()]);
    }
    let parts: Vec<String> = trimmed.split_ascii_whitespace().map(String::from).collect();
    (!parts.is_empty()).then_some(parts)
}

#[derive(Clone, Debug, PartialEq)]
pub struct StallEvent {
    pub ticket_name: String,
    pub inactive_since: f64,
    pub elapsed_seconds: f64,
    pub cpu_delta: f64,
}

#[derive(Clone, Debug)]
struct Entry {
    last_cpu: HashMap<i64, f64>,
    accum_delta: f64,
    inactive_since: f64,
    stalled: bool,
}

#[derive(Default, Debug)]
pub struct StallTracker {
    entries: HashMap<String, Entry>,
}

impl StallTracker {
    /// Update tracked CPU activity for all running tickets.
    /// Returns newly-stalled events and whether the set of stalled tickets changed.
    pub fn observe(
        &mut self,
        tickets: &[TicketFile],
        table: &BTreeMap<i64, Process>,
        now: f64,
        config: &StallConfig,
    ) -> (Vec<StallEvent>, bool) {
        let Some(threshold) = config.threshold else {
            let had_stalled = self.entries.values().any(|e| e.stalled);
            self.entries.clear();
            return (Vec::new(), had_stalled);
        };
        if table.is_empty() {
            return (Vec::new(), false);
        }

        let running_names: HashSet<&str> = tickets
            .iter()
            .filter(|t| t.started)
            .map(|t| t.name.as_str())
            .collect();
        let mut state_changed = false;
        self.entries.retain(|name, entry| {
            let keep = running_names.contains(name.as_str());
            if !keep && entry.stalled {
                state_changed = true;
            }
            keep
        });

        let waiting_owners: HashSet<i64> = tickets
            .iter()
            .filter(|t| !t.started)
            .map(|t| t.pid)
            .collect();

        let mut events = Vec::new();
        for t in tickets.iter().filter(|t| t.started) {
            let Some(current_cpu) = processes::descendant_cpu(table, t.pid, &waiting_owners) else {
                if let Some(removed) = self.entries.remove(&t.name) {
                    if removed.stalled {
                        state_changed = true;
                    }
                }
                continue;
            };
            match self.entries.get_mut(&t.name) {
                Some(entry) => {
                    let delta: f64 = current_cpu
                        .iter()
                        .map(|(pid, &cpu)| match entry.last_cpu.get(pid) {
                            Some(&old) => (cpu - old).max(0.0),
                            None => cpu.max(0.0),
                        })
                        .sum();
                    entry.accum_delta += delta;
                    entry.last_cpu = current_cpu;
                    if entry.accum_delta > config.cpu_threshold {
                        if entry.stalled {
                            entry.stalled = false;
                            state_changed = true;
                        }
                        entry.inactive_since = now;
                        entry.accum_delta = 0.0;
                    } else {
                        let elapsed = (now - entry.inactive_since).max(0.0);
                        if !entry.stalled && elapsed >= threshold.as_secs_f64() {
                            entry.stalled = true;
                            state_changed = true;
                            events.push(StallEvent {
                                ticket_name: t.name.clone(),
                                inactive_since: entry.inactive_since,
                                elapsed_seconds: elapsed,
                                cpu_delta: entry.accum_delta,
                            });
                        }
                    }
                }
                None => {
                    self.entries.insert(
                        t.name.clone(),
                        Entry {
                            last_cpu: current_cpu,
                            accum_delta: 0.0,
                            inactive_since: now,
                            stalled: false,
                        },
                    );
                }
            }
        }
        (events, state_changed)
    }

    pub fn stalled_map(&self) -> BTreeMap<String, f64> {
        self.entries
            .iter()
            .filter(|(_, e)| e.stalled)
            .map(|(name, e)| (name.clone(), e.inactive_since))
            .collect()
    }
}

pub fn clear_state(dir: &Path) {
    let _removed = std::fs::remove_file(dir.join(STALLED_STATE));
}

pub fn write_state(dir: &Path, stalled: &BTreeMap<String, f64>) {
    let path = dir.join(STALLED_STATE);
    if stalled.is_empty() {
        let _removed = std::fs::remove_file(&path);
        return;
    }
    let object: Object = stalled
        .iter()
        .map(|(name, &since)| {
            (
                name.clone(),
                Value::Number {
                    value: since,
                    integer: false,
                    text: format!("{since:.3}"),
                },
            )
        })
        .collect();
    let payload = json::dump(&object);
    let tmp = dir.join(format!("{STALLED_STATE}.{}.tmp", std::process::id()));
    if std::fs::write(&tmp, payload.as_bytes()).is_ok() {
        let _renamed = std::fs::rename(&tmp, &path);
    }
}

pub fn read_state(dir: &Path) -> BTreeMap<String, f64> {
    let Ok(raw) = std::fs::read_to_string(dir.join(STALLED_STATE)) else {
        return BTreeMap::new();
    };
    let Some(object) = json::parse_object(&raw) else {
        return BTreeMap::new();
    };
    object
        .into_iter()
        .filter_map(|(k, v)| match v {
            Value::Number { value, .. } if value.is_finite() => Some((k, value)),
            _ => None,
        })
        .collect()
}

pub fn format_duration(seconds: f64) -> String {
    let total = seconds.max(0.0).floor() as u64;
    if total >= 3600 {
        format!(
            "{}時間{}分{}秒",
            total / 3600,
            (total % 3600) / 60,
            total % 60
        )
    } else if total >= 60 {
        format!("{}分{}秒", total / 60, total % 60)
    } else {
        format!("{total}秒")
    }
}

/// Invoke the configured notification command in a detached thread with a bounded timeout.
/// Passes ticket metadata via environment variables only (never invokes a shell).
pub fn notify_async(cmd: &[String], queue_dir: &Path, ticket: &TicketFile, event: &StallEvent) {
    let Some((program, args)) = cmd.split_first() else {
        return;
    };
    let program = program.clone();
    let args: Vec<String> = args.to_vec();
    let envs = vec![
        ("HEAVY_QUEUE_EVENT".to_string(), "stalled".to_string()),
        ("HEAVY_QUEUE_TICKET".to_string(), ticket.name.clone()),
        ("HEAVY_QUEUE_PID".to_string(), ticket.pid.to_string()),
        ("HEAVY_QUEUE_WORKTREE".to_string(), ticket.worktree.clone()),
        (
            "HEAVY_QUEUE_STALL_ELAPSED_SECONDS".to_string(),
            format!("{:.1}", event.elapsed_seconds),
        ),
        (
            "HEAVY_QUEUE_STALL_CPU_DELTA_SECONDS".to_string(),
            format!("{:.2}", event.cpu_delta),
        ),
        (
            "HEAVY_QUEUE_DIR".to_string(),
            queue_dir.display().to_string(),
        ),
    ];
    let _handle = std::thread::spawn(move || {
        let mut command = Command::new(&program);
        command
            .args(&args)
            .envs(envs)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .process_group(0);
        let Ok(mut child) = command.spawn() else {
            return;
        };
        let pgid = child.id();
        let deadline = Instant::now() + NOTIFY_TIMEOUT;
        loop {
            match child.try_wait() {
                Ok(Some(_)) | Err(_) => return,
                Ok(None) if Instant::now() >= deadline => {
                    let _pg = Command::new("kill")
                        .args(["-KILL", &format!("-{pgid}")])
                        .stdin(Stdio::null())
                        .stdout(Stdio::null())
                        .stderr(Stdio::null())
                        .status();
                    let _killed = child.kill();
                    let _reaped = child.wait();
                    return;
                }
                Ok(None) => std::thread::sleep(Duration::from_millis(50)),
            }
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ticket(name: &str, pid: i64, started: bool) -> TicketFile {
        TicketFile {
            name: name.into(),
            pid,
            worktree: "/w".into(),
            enqueued: 0.0,
            exclusive: false,
            requested: None,
            legacy: false,
            started,
            repo: Some("o/r".into()),
            kind: None,
            began: Some(0.0),
            priority: None,
            ages: true,
            decider: true,
            confirms: true,
        }
    }

    fn proc_table(entries: &[(i64, i64, f64)]) -> BTreeMap<i64, Process> {
        entries
            .iter()
            .map(|&(pid, parent, cpu)| {
                (
                    pid,
                    Process {
                        parent,
                        name: "cmd".into(),
                        elapsed: Some(10.0),
                        cpu: Some(cpu),
                    },
                )
            })
            .collect()
    }

    #[test]
    fn config_parses_defaults_disable_and_overrides() {
        let empty = HashMap::new();
        let def = StallConfig::from_env(&empty);
        assert_eq!(def.threshold, Some(Duration::from_secs(900)));
        assert_eq!(def.cpu_threshold, 0.5);
        assert_eq!(def.notify_cmd, None);

        let disabled = HashMap::from([("HEAVY_QUEUE_STALL_SECONDS".into(), "0".into())]);
        assert_eq!(StallConfig::from_env(&disabled).threshold, None);

        let custom = HashMap::from([
            ("HEAVY_QUEUE_STALL_SECONDS".into(), "12.5".into()),
            ("HEAVY_QUEUE_STALL_CPU_SECONDS".into(), "0.25".into()),
            (
                "HEAVY_QUEUE_STALL_NOTIFY_CMD".into(),
                "/usr/bin/env echo".into(),
            ),
        ]);
        let cfg = StallConfig::from_env(&custom);
        assert_eq!(cfg.threshold, Some(Duration::from_secs_f64(12.5)));
        assert_eq!(cfg.cpu_threshold, 0.25);
        assert_eq!(
            cfg.notify_cmd,
            Some(vec!["/usr/bin/env".into(), "echo".into()])
        );

        let invalid = HashMap::from([
            ("HEAVY_QUEUE_STALL_SECONDS".into(), "1e300".into()),
            ("HEAVY_QUEUE_STALL_CPU_SECONDS".into(), "-1".into()),
        ]);
        let fallback = StallConfig::from_env(&invalid);
        assert_eq!(fallback.threshold, Some(Duration::from_secs(900)));
        assert_eq!(fallback.cpu_threshold, 0.5);
    }

    #[test]
    fn tracker_detects_stall_deduplicates_and_recovers_on_cpu_activity() {
        let cfg = StallConfig {
            threshold: Some(Duration::from_secs(10)),
            cpu_threshold: 0.5,
            notify_cmd: None,
        };
        let tickets = vec![ticket("1.ticket", 100, true)];
        let mut tracker = StallTracker::default();

        // t=0: first observation
        let (ev, ch) = tracker.observe(
            &tickets,
            &proc_table(&[(100, 1, 0.1), (101, 100, 0.0)]),
            0.0,
            &cfg,
        );
        assert!(ev.is_empty() && !ch);

        // t=9: still below threshold
        let (ev, ch) = tracker.observe(
            &tickets,
            &proc_table(&[(100, 1, 0.1), (101, 100, 0.2)]),
            9.0,
            &cfg,
        );
        assert!(ev.is_empty() && !ch);

        // t=10: crosses threshold -> stalled once
        let (ev, ch) = tracker.observe(
            &tickets,
            &proc_table(&[(100, 1, 0.1), (101, 100, 0.2)]),
            10.0,
            &cfg,
        );
        assert_eq!(ev.len(), 1);
        assert!(ch);
        assert_eq!(ev[0].ticket_name, "1.ticket");
        assert_eq!(tracker.stalled_map().get("1.ticket"), Some(&0.0));

        // t=15: still stalled -> no duplicate event
        let (ev, ch) = tracker.observe(
            &tickets,
            &proc_table(&[(100, 1, 0.1), (101, 100, 0.2)]),
            15.0,
            &cfg,
        );
        assert!(ev.is_empty() && !ch);

        // t=20: child burns > 0.5s CPU -> recovers
        let (ev, ch) = tracker.observe(
            &tickets,
            &proc_table(&[(100, 1, 0.1), (101, 100, 1.0)]),
            20.0,
            &cfg,
        );
        assert!(ev.is_empty() && ch);
        assert!(tracker.stalled_map().is_empty());

        // t=30: stalled again after recovery -> fires second event
        let (ev, ch) = tracker.observe(
            &tickets,
            &proc_table(&[(100, 1, 0.1), (101, 100, 1.0)]),
            30.0,
            &cfg,
        );
        assert_eq!(ev.len(), 1);
        assert!(ch);
        assert_eq!(tracker.stalled_map().get("1.ticket"), Some(&20.0));
    }

    #[test]
    fn nested_waiting_ticket_polling_cpu_still_triggers_stall() {
        let cfg = StallConfig {
            threshold: Some(Duration::from_secs(10)),
            cpu_threshold: 0.5,
            notify_cmd: None,
        };
        // Outer ticket (pid 100) is running; inner ticket (pid 101) is waiting in the queue
        // and burning small polling CPU as a child of 100.
        let tickets = vec![
            ticket("1.ticket", 100, true),
            ticket("2.ticket", 101, false),
        ];
        let mut tracker = StallTracker::default();

        let (ev, _) = tracker.observe(
            &tickets,
            &proc_table(&[(100, 1, 0.1), (101, 100, 0.1)]),
            0.0,
            &cfg,
        );
        assert!(ev.is_empty());

        let (ev, ch) = tracker.observe(
            &tickets,
            &proc_table(&[(100, 1, 0.1), (101, 100, 2.0)]),
            10.0,
            &cfg,
        );
        assert_eq!(ev.len(), 1);
        assert!(ch);
        assert_eq!(ev[0].ticket_name, "1.ticket");
    }

    #[test]
    fn format_duration_renders_seconds_minutes_and_hours() {
        assert_eq!(format_duration(2.9), "2秒");
        assert_eq!(format_duration(905.0), "15分5秒");
        assert_eq!(format_duration(4860.0), "1時間21分0秒");
    }
}
