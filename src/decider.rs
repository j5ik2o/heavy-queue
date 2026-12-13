//! The resident decider: the one process that judges the queue. Each pass, under the queue's
//! start lock, it drops dead owners' tickets, rereads the limit, and creates the started marker
//! of every ticket whose owner waits for it (`"decider": true`) and that `decide::may_start`
//! lets start. Everything it knows is in the queue's files, so a restarted decider goes on
//! where the last one stopped.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs::{File, OpenOptions, TryLockError};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use crate::io::{decide_all, Record};
use crate::processes::{self, Process};
use crate::stall::{self, StallConfig, StallTracker};
use crate::tickets::{self, TicketFile};

pub const START_LOCK: &str = ".start.lock";
pub const DECIDER_LOCK: &str = ".decider.lock";
/// Held for life by the resident decider (the LaunchAgent's), also while it waits for DECIDER_LOCK.
pub const RESIDENT_LOCK: &str = ".decider.resident";
/// Whether the decider's last start was a priority ticket ("1") or not ("0"); read and written
/// under the start lock, so a restarted decider keeps the turns of `priority_allowed`.
pub const LAST_PRIORITY: &str = ".decider.last-priority";
/// One line per start, skip and take-back, in the queue directory, for whoever watches the queue.
pub const EVENTS_LOG: &str = "decider-events.log";
/// Past this size the log is moved to `decider-events.log.1` and a new one begins.
const EVENTS_MAX_BYTES: u64 = 10 * 1024 * 1024;
pub const DEFAULT_SLOTS: usize = 3;
pub const PASS_INTERVAL: Duration = Duration::from_millis(250);
const PROCESS_INTERVAL: Duration = Duration::from_secs(5);
/// A ticket of a copy that judges itself, chosen this long without starting, is passed over.
/// Such an owner agrees with this rule within its 0.5 s poll unless its own rule differs.
pub const STALL: Duration = Duration::from_secs(10);
/// A start the decider gave is taken back when the run has not begun its command this long after
/// (its owner is stopped, say): the slot would stay taken while nothing runs.
pub const START_UNCONFIRMED: Duration = Duration::from_secs(30);
/// A ticket whose start was taken back is not chosen again for this long.
pub const TAKEN_BACK: Duration = Duration::from_secs(60);

#[derive(Clone, Debug)]
pub struct Queue {
    pub dir: PathBuf,
    pub config: PathBuf,
    pub stall: StallConfig,
}

impl Queue {
    /// HEAVY_QUEUE_DIR, FRAKTOR_CHECK_PR_QUEUE_DIR or the default; HEAVY_QUEUE_CONFIG or the default.
    pub fn from_env(env: &HashMap<String, String>) -> Queue {
        let home = PathBuf::from(env.get("HOME").cloned().unwrap_or_else(|| "~".into()));
        let first = |names: &[&str]| {
            names
                .iter()
                .find_map(|n| env.get(*n).filter(|v| !v.is_empty()).cloned())
        };
        Queue {
            dir: first(&["HEAVY_QUEUE_DIR", "FRAKTOR_CHECK_PR_QUEUE_DIR"])
                .map_or_else(|| home.join(".cache/heavy-queue/queue"), PathBuf::from),
            config: first(&["HEAVY_QUEUE_CONFIG"])
                .map_or_else(|| home.join(".config/heavy-queue/slots"), PathBuf::from),
            stall: StallConfig::from_env(env),
        }
    }

    /// The machine-wide limit, read again each time; a missing or broken file means the default.
    pub fn machine_slots(&self) -> usize {
        std::fs::read_to_string(&self.config)
            .ok()
            .map(|raw| raw.trim().to_string())
            .filter(|raw| !raw.is_empty() && raw.bytes().all(|b| b.is_ascii_digit()))
            .and_then(|raw| raw.parse::<usize>().ok())
            .filter(|&slots| slots >= 1)
            .unwrap_or(DEFAULT_SLOTS)
    }
}

pub fn now_seconds() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0.0, |d| d.as_secs_f64())
}

pub fn last_priority(queue: &Queue) -> bool {
    std::fs::read_to_string(queue.dir.join(LAST_PRIORITY)).is_ok_and(|raw| raw.trim() == "1")
}

fn set_last_priority(queue: &Queue, priority: bool) -> std::io::Result<()> {
    std::fs::write(
        queue.dir.join(LAST_PRIORITY),
        if priority { "1\n" } else { "0\n" },
    )
}

/// `may_start` for every ticket, with the tickets in `skipped` never chosen.
pub fn decisions(
    tickets: &[TicketFile],
    machine: usize,
    now: f64,
    skipped: &HashSet<String>,
    last_priority: bool,
) -> Vec<bool> {
    let records: Vec<Record> = tickets
        .iter()
        .map(|t| Record {
            exclusive: t.exclusive,
            started: t.started,
            repo: t.repo.clone(),
            kind: t.kind.clone(),
            requested: t.requested,
            priority: t.priority.clone(),
            ages: t.ages,
            enqueued: t.enqueued,
            skipped: skipped.contains(&t.name),
        })
        .collect();
    decide_all(&records, machine as i64, Some(now), last_priority)
}

/// The ticket the fair order chooses: at most one (`one_at_a_time`).
fn chosen(tickets: &[TicketFile], decided: &[bool]) -> Option<usize> {
    (0..tickets.len()).find(|&i| decided[i] && !tickets[i].exclusive && tickets[i].repo.is_some())
}

/// The running count of the rule: started tickets, and older copies' tickets inside their own
/// limit by position.
fn rule_running(tickets: &[TicketFile], machine: usize) -> usize {
    let limit = |t: &TicketFile| {
        t.requested
            .map_or(machine, |r| (r.max(0) as usize).min(machine))
    };
    tickets
        .iter()
        .enumerate()
        .filter(|(p, t)| t.started || (t.repo.is_none() && *p < limit(t)))
        .count()
}

/// `y-m-d` of a count of days since 1970-01-01 (proleptic Gregorian).
fn civil_date(days: i64) -> (i64, i64, i64) {
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    (yoe + era * 400 + i64::from(month <= 2), month, day)
}

/// Local time with its offset, as `2026-12-07T05:14:42+09:00`.
pub fn timestamp(seconds: f64, offset: i64) -> String {
    let local = seconds.floor() as i64 + offset;
    let (year, month, day) = civil_date(local.div_euclid(86_400));
    let clock = local.rem_euclid(86_400);
    let sign = if offset < 0 { '-' } else { '+' };
    format!(
        "{year:04}-{month:02}-{day:02}T{:02}:{:02}:{:02}{sign}{:02}:{:02}",
        clock / 3600,
        clock / 60 % 60,
        clock % 60,
        offset.abs() / 3600,
        offset.abs() / 60 % 60
    )
}

/// One line of `decider-events.log`, with `queued_at` and `waited_s` appended at the end so
/// readers of the existing prefix keep working.
fn format_event(
    now: f64,
    offset: i64,
    kind: &str,
    t: &TicketFile,
    reason: &str,
    running: usize,
    machine: usize,
) -> String {
    let waited_s = (now.floor() as i64)
        .saturating_sub(t.enqueued.floor() as i64)
        .max(0);
    format!(
        "{} {kind} {} {} reason=\"{reason}\" running={running} limit={machine} queued_at={} waited_s={waited_s}\n",
        timestamp(now, offset),
        t.name,
        t.worktree,
        timestamp(t.enqueued, offset),
    )
}

/// Why a ticket was started, in the words of the rule.
fn start_reason(t: &TicketFile, now: f64) -> &'static str {
    if t.exclusive {
        "exclusive ticket at the head of the queue"
    } else if t.repo.is_none() {
        "older copy's ticket inside its limit by position"
    } else if t.priority.as_deref().is_some_and(|p| !p.is_empty()) {
        "priority"
    } else if t.ages && now - t.enqueued >= 3600.0 {
        "waited over an hour"
    } else {
        "fair order"
    }
}

#[derive(Default)]
pub struct Decider {
    parents: HashMap<i64, Option<f64>>,
    process_table: BTreeMap<i64, Process>,
    parents_read: Option<Instant>,
    chosen_since: Option<(String, Instant)>,
    skipped: HashSet<String>,
    taken_back: HashMap<String, Instant>,
    stall: StallTracker,
    offset: Option<i64>,
}

pub struct Pass {
    pub live: usize,
    pub granted: Vec<String>,
}

impl Decider {
    pub fn pass(&mut self, queue: &Queue) -> std::io::Result<Pass> {
        let sample_interval = queue.stall.threshold.map_or(PROCESS_INTERVAL, |t| {
            PROCESS_INTERVAL.min(t / 4).max(PASS_INTERVAL)
        });
        let mut sampled_processes = false;
        if self
            .parents_read
            .is_none_or(|at| at.elapsed() >= sample_interval)
        {
            let table = processes::process_table();
            self.parents = processes::command_starts(&table, now_seconds());
            self.process_table = table;
            self.parents_read = Some(Instant::now());
            sampled_processes = true;
        }
        let lock = OpenOptions::new()
            .create(true)
            .append(true)
            .open(queue.dir.join(START_LOCK))?;
        lock.lock()?;
        tickets::mark_positional(&queue.dir);
        let mut tickets =
            processes::with_running_owners(tickets::live_tickets(&queue.dir), &self.parents);
        let machine = queue.machine_slots();
        self.take_back_unconfirmed(queue, machine, &mut tickets)?;
        let waiting: HashSet<&String> = tickets
            .iter()
            .filter(|t| !t.started)
            .map(|t| &t.name)
            .collect();
        self.skipped.retain(|name| waiting.contains(name));
        self.taken_back
            .retain(|name, at| waiting.contains(name) && at.elapsed() < TAKEN_BACK);
        let mut granted = Vec::new();
        loop {
            let passed_over: HashSet<String> = self
                .skipped
                .iter()
                .chain(self.taken_back.keys())
                .cloned()
                .collect();
            let now = now_seconds();
            let decided = decisions(&tickets, machine, now, &passed_over, last_priority(queue));
            if let Some(i) = (0..tickets.len())
                .find(|&i| decided[i] && tickets[i].decider && !tickets[i].started)
            {
                let running = rule_running(&tickets, machine);
                self.log(
                    queue,
                    now,
                    "start",
                    &tickets[i],
                    start_reason(&tickets[i], now),
                    (running, machine),
                );
                tickets::grant(&queue.dir, &tickets[i].name)?;
                set_last_priority(
                    queue,
                    tickets[i]
                        .priority
                        .as_deref()
                        .is_some_and(|p| !p.is_empty()),
                )?;
                tickets[i].started = true;
                granted.push(tickets[i].name.clone());
                continue;
            }
            match chosen(&tickets, &decided).map(|i| tickets[i].name.clone()) {
                Some(name) => {
                    let since = match &self.chosen_since {
                        Some((known, at)) if *known == name => *at,
                        _ => Instant::now(),
                    };
                    if since.elapsed() >= STALL {
                        if let Some(t) = tickets.iter().find(|t| t.name == name) {
                            let running = rule_running(&tickets, machine);
                            let reason = "chosen 10 s without starting; its owner judges itself";
                            self.log(queue, now, "skip", t, reason, (running, machine));
                        }
                        self.skipped.insert(name);
                        self.chosen_since = None;
                        continue;
                    }
                    self.chosen_since = Some((name, since));
                }
                None => self.chosen_since = None,
            }
            break;
        }
        tickets::drop_orphan_markers(&queue.dir);
        lock.unlock()?;
        if sampled_processes {
            let now = now_seconds();
            let (events, state_changed) =
                self.stall
                    .observe(&tickets, &self.process_table, now, &queue.stall);
            let running = rule_running(&tickets, machine);
            for event in &events {
                if let Some(ticket) = tickets.iter().find(|t| t.name == event.ticket_name) {
                    let reason = format!(
                        "child cpu delta {:.2}s <= {:.2}s for {}s",
                        event.cpu_delta,
                        queue.stall.cpu_threshold,
                        event.elapsed_seconds.floor() as u64,
                    );
                    self.log(queue, now, "stalled", ticket, &reason, (running, machine));
                    if let Some(cmd) = &queue.stall.notify_cmd {
                        stall::notify_async(cmd, &queue.dir, ticket, event);
                    }
                }
            }
            if state_changed {
                stall::write_state(&queue.dir, &self.stall.stalled_map());
            }
        }
        Ok(Pass {
            live: tickets.len(),
            granted,
        })
    }

    /// Under the start lock: a client ticket started START_UNCONFIRMED ago whose run has not
    /// written its running marker loses its start. The client starts its command under the same
    /// lock and only while its marker exists, so no command runs uncounted.
    fn take_back_unconfirmed(
        &mut self,
        queue: &Queue,
        machine: usize,
        tickets: &mut [TicketFile],
    ) -> std::io::Result<()> {
        let now = now_seconds();
        for i in 0..tickets.len() {
            let t = &tickets[i];
            if !(t.decider && t.confirms && t.started) {
                continue;
            }
            let unconfirmed = !tickets::running_marker(&queue.dir.join(&t.name)).exists();
            if unconfirmed
                && t.began
                    .is_some_and(|began| now - began >= START_UNCONFIRMED.as_secs_f64())
            {
                let running = rule_running(tickets, machine);
                let reason =
                    "no running marker 30 s after the start; the start goes to the next ticket";
                self.log(
                    queue,
                    now,
                    "take-back",
                    &tickets[i],
                    reason,
                    (running, machine),
                );
                tickets::revoke(&queue.dir, &tickets[i].name)?;
                tickets[i].started = false;
                tickets[i].began = None;
                self.taken_back
                    .insert(tickets[i].name.clone(), Instant::now());
            }
        }
        Ok(())
    }

    /// Append one line to the events log; a failure to write it never stops the decision.
    fn log(
        &mut self,
        queue: &Queue,
        now: f64,
        kind: &str,
        t: &TicketFile,
        reason: &str,
        (running, machine): (usize, usize),
    ) {
        let offset = *self.offset.get_or_insert_with(utc_offset_seconds);
        let path = queue.dir.join(EVENTS_LOG);
        if std::fs::metadata(&path).is_ok_and(|m| m.len() > EVENTS_MAX_BYTES) {
            let _moved = std::fs::rename(&path, queue.dir.join(format!("{EVENTS_LOG}.1")));
        }
        let line = format_event(now, offset, kind, t, reason, running, machine);
        if let Ok(mut file) = OpenOptions::new().create(true).append(true).open(&path) {
            let _written = file.write_all(line.as_bytes());
        }
    }
}

pub enum Mode {
    /// The LaunchAgent's decider: waits for the decider lock and keeps it.
    Resident,
    /// Started by a waiting run: gives way to a resident, and ends after `idle` with no ticket
    /// or once its queue directory is gone.
    OnDemand { idle: Duration },
}

fn held(file: &File) -> std::io::Result<bool> {
    match file.try_lock() {
        Ok(()) => Ok(true),
        Err(TryLockError::WouldBlock) => Ok(false),
        Err(TryLockError::Error(e)) => Err(e),
    }
}

fn resident_waiting(queue: &Queue) -> bool {
    File::open(queue.dir.join(RESIDENT_LOCK))
        .is_ok_and(|file| matches!(file.try_lock(), Err(TryLockError::WouldBlock)))
}

/// Hold the decider lock and judge the queue every PASS_INTERVAL. A second resident, or an
/// on-demand decider that finds the lock taken, returns at once.
pub fn run(queue: &Queue, mode: Mode) -> std::io::Result<()> {
    std::fs::create_dir_all(&queue.dir)?;
    let _resident = match mode {
        Mode::Resident => {
            let file = OpenOptions::new()
                .create(true)
                .truncate(false)
                .write(true)
                .open(queue.dir.join(RESIDENT_LOCK))?;
            if !held(&file)? {
                return Ok(());
            }
            Some(file)
        }
        Mode::OnDemand { .. } => None,
    };
    let mut lock = OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(queue.dir.join(DECIDER_LOCK))?;
    match mode {
        // An on-demand decider sees this resident waiting and ends within one pass.
        Mode::Resident => lock.lock()?,
        Mode::OnDemand { .. } => {
            if !held(&lock)? {
                return Ok(());
            }
        }
    }
    lock.set_len(0)?;
    writeln!(lock, "{}", std::process::id())?;
    stall::clear_state(&queue.dir);
    let mut decider = Decider::default();
    let mut idle_since = Instant::now();
    loop {
        match decider.pass(queue) {
            Ok(pass) if pass.live > 0 => idle_since = Instant::now(),
            Ok(_) => {}
            Err(e) => eprintln!("heavy-queue-decider: {e}"),
        }
        if let Mode::OnDemand { idle } = mode {
            let removed = !queue.dir.join(DECIDER_LOCK).exists();
            if removed || resident_waiting(queue) || idle_since.elapsed() >= idle {
                return Ok(());
            }
        }
        std::thread::sleep(PASS_INTERVAL);
    }
}

/// The pid written in the decider lock while a decider holds it.
pub fn running_decider(queue: &Queue) -> Option<String> {
    let file = File::open(queue.dir.join(DECIDER_LOCK)).ok()?;
    match file.try_lock() {
        Err(TryLockError::WouldBlock) => Some(
            std::fs::read_to_string(queue.dir.join(DECIDER_LOCK))
                .unwrap_or_default()
                .trim()
                .to_string(),
        ),
        _ => None,
    }
}

fn utc_offset_seconds() -> i64 {
    std::process::Command::new("date")
        .arg("+%z")
        .output()
        .ok()
        .and_then(|out| {
            let raw = String::from_utf8_lossy(&out.stdout).trim().to_string();
            let sign = if raw.starts_with('-') { -1 } else { 1 };
            let digits = raw.trim_start_matches(['+', '-']);
            let (h, m) = (
                digits.get(..2)?.parse::<i64>().ok()?,
                digits.get(2..4)?.parse::<i64>().ok()?,
            );
            Some(sign * (h * 3600 + m * 60))
        })
        .unwrap_or(0)
}

fn clock(seconds: f64, offset: i64) -> String {
    let local = (seconds.floor() as i64 + offset).rem_euclid(86400);
    format!(
        "{:02}:{:02}:{:02}",
        local / 3600,
        local / 60 % 60,
        local % 60
    )
}

pub fn describe(t: &TicketFile, offset: i64) -> String {
    let enqueued = clock(t.enqueued, offset);
    let mark = if t.exclusive {
        " [独占]".to_string()
    } else if let Some(kind) = &t.kind {
        format!(" [種類 {kind}]")
    } else {
        t.priority
            .as_deref()
            .filter(|p| !p.is_empty())
            .map_or(String::new(), |p| format!(" [優先 {p}]"))
    };
    if !t.started {
        return format!("pid {} {}{mark}（{enqueued} から）", t.pid, t.worktree);
    }
    let began = t.began.map_or("実行の開始時刻は不明".to_string(), |b| {
        format!("{} から実行", clock(b, offset))
    });
    format!(
        "pid {} {}{mark}（{enqueued} に並び、{began}）",
        t.pid, t.worktree
    )
}

/// What `heavy-queue status` prints.
pub fn status(queue: &Queue) -> String {
    let machine = queue.machine_slots();
    let offset = utc_offset_seconds();
    let mut out = vec![format!(
        "heavy-queue の同時実行の上限: {machine}（{}、列 {}）",
        queue.config.display(),
        queue.dir.display()
    )];
    let decider_pid = running_decider(queue);
    out.push(match &decider_pid {
        Some(pid) => format!("判定役: pid {pid}"),
        None => "判定役が動いていません（待っている札は始まりません）".to_string(),
    });
    let stalled = if decider_pid.is_some() {
        stall::read_state(&queue.dir)
    } else {
        BTreeMap::new()
    };
    let tickets = if queue.dir.is_dir() {
        tickets::live_tickets(&queue.dir)
    } else {
        Vec::new()
    };
    if tickets.is_empty() {
        out.push("実行中も順番待ちもありません".into());
    }
    let now = now_seconds();
    let table: BTreeMap<i64, Process> = processes::process_table();
    let starts = processes::command_starts(&table, now);
    let tickets = processes::with_running_owners(tickets, &starts);
    let decided = decisions(
        &tickets,
        machine,
        now,
        &HashSet::new(),
        last_priority(queue),
    );
    let mut waiting = 0;
    for (i, t) in tickets.iter().enumerate() {
        let label = if t.started {
            // A started ticket runs its command as a direct child, whatever its name.
            if table.is_empty() || table.values().any(|p| p.parent == t.pid) {
                if let Some(&inactive_since) = stalled.get(&t.name) {
                    let elapsed = stall::format_duration((now - inactive_since).max(0.0));
                    format!("実行中（止まっている見込み: {elapsed} CPU 動きなし）")
                } else {
                    "実行中".to_string()
                }
            } else {
                "実行中（コマンドのプロセスが無い）".to_string()
            }
        } else if t.legacy && table.is_empty() {
            "旧版の札（実行中か順番待ちかは分からない）".to_string()
        } else if !t.legacy && decided[i] {
            if t.decider {
                "開始するところ".to_string()
            } else {
                format!(
                    "開始するところ（自分で判定する版の持ち主。始まらなければ{}秒で飛ばされる）",
                    STALL.as_secs()
                )
            }
        } else {
            waiting += 1;
            format!("順番待ち {waiting} 番目")
        };
        out.push(format!("{label}: {}", describe(t, offset)));
    }
    let owners: HashSet<i64> = tickets.iter().map(|t| t.pid).collect();
    for pid in processes::unqueued(&table, &owners) {
        out.push(format!(
            "列の外: pid {pid} {} {}",
            table[&pid].name,
            processes::working_directory(pid)
        ));
    }
    out.join("\n")
}

pub fn marker_exists(queue: &Queue, name: &str) -> bool {
    tickets::started_marker(&Path::new(&queue.dir).join(name)).exists()
}

#[cfg(test)]
mod tests {
    use super::{format_event, timestamp};
    use crate::tickets::TicketFile;

    fn sample_ticket(enqueued: f64) -> TicketFile {
        TicketFile {
            name: "00000000000000000767-73965.ticket".into(),
            pid: 73965,
            worktree: "/Users/me/madtom-2".into(),
            enqueued,
            exclusive: false,
            requested: None,
            legacy: false,
            started: false,
            repo: Some("o/alpha".into()),
            kind: None,
            began: None,
            priority: Some("bug:#1".into()),
            ages: true,
            decider: true,
            confirms: true,
        }
    }

    #[test]
    fn timestamps_read_as_local_time_with_the_offset() {
        assert_eq!(
            timestamp(1_796_587_937.6, 9 * 3600),
            "2026-12-07T05:12:17+09:00"
        );
        assert_eq!(timestamp(0.0, 0), "1970-01-01T00:00:00+00:00");
        assert_eq!(
            timestamp(951_782_400.0, -5 * 3600),
            "2000-02-28T19:00:00-05:00"
        );
    }

    #[test]
    fn event_lines_append_queued_at_and_waited_s_after_the_existing_fields() {
        let now = 1_796_587_937.6; // 2026-12-07T05:12:17+09:00
        let t = sample_ticket(now - 60.0); // 2026-12-07T05:11:17+09:00
        assert_eq!(
            format_event(now, 9 * 3600, "start", &t, "priority", 3, 5),
            "2026-12-07T05:12:17+09:00 start 00000000000000000767-73965.ticket /Users/me/madtom-2 \
             reason=\"priority\" running=3 limit=5 queued_at=2026-12-07T05:11:17+09:00 waited_s=60\n"
        );
        assert_eq!(
            format_event(now, 9 * 3600, "take-back", &t, "no running marker 30 s after the start; the start goes to the next ticket", 5, 5),
            "2026-12-07T05:12:17+09:00 take-back 00000000000000000767-73965.ticket /Users/me/madtom-2 \
             reason=\"no running marker 30 s after the start; the start goes to the next ticket\" running=5 limit=5 \
             queued_at=2026-12-07T05:11:17+09:00 waited_s=60\n"
        );
    }

    #[test]
    fn waited_s_clamps_negative_clock_skew_to_zero() {
        let now = 1_796_587_937.6;
        let future = sample_ticket(now + 5.0);
        assert!(
            format_event(now, 9 * 3600, "start", &future, "fair order", 0, 3)
                .ends_with(" queued_at=2026-12-07T05:12:22+09:00 waited_s=0\n")
        );
    }
}
