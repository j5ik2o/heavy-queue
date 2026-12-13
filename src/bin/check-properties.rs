//! Check the statements of lean/HeavyQueue/Properties.lean on random queues against
//! `decide::may_start`, and print the first queue that breaks each one. It names which property
//! a broken rule (scripts/mutants.py) gives up; the proofs cover every queue. Every word below
//! (running, tier, load, candidate) is written here again, apart from src/decide.rs, so a broken
//! rule cannot change what the check means.

use heavy_queue::decide::{limit, may_start, Ticket};

const AGED: u64 = 3600 << 22;

struct Rng(u64);

impl Rng {
    fn below(&mut self, n: u64) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0 % n
    }
}

fn running_at(ts: &[Ticket], machine: usize, p: usize) -> bool {
    ts[p].started || (ts[p].repo.is_none() && p < limit(machine, ts[p].requested))
}

fn running(ts: &[Ticket], machine: usize) -> usize {
    (0..ts.len())
        .filter(|&p| running_at(ts, machine, p))
        .count()
}

fn others_running(ts: &[Ticket], machine: usize) -> usize {
    (0..ts.len())
        .filter(|&p| running_at(ts, machine, p) && !ts[p].priority)
        .count()
}

fn aged(t: &Ticket, now: Option<u64>) -> bool {
    t.ages && now.is_some_and(|n| t.enqueued + AGED <= n)
}

fn tier(t: &Ticket, now: Option<u64>) -> usize {
    if t.priority {
        0
    } else if aged(t, now) {
        1
    } else {
        2
    }
}

/// Inside the aged tier only the queue order counts; in the priority tier the repository's running
/// tickets; in the last tier those of them that are not priority tickets.
fn load(ts: &[Ticket], machine: usize, now: Option<u64>, k: usize) -> usize {
    let level = tier(&ts[k], now);
    if level == 1 {
        return 0;
    }
    (0..ts.len())
        .filter(|&p| running_at(ts, machine, p) && ts[k].repo.is_some() && ts[p].repo == ts[k].repo)
        .filter(|&p| level == 0 || !ts[p].priority)
        .count()
}

/// No running ticket is of the ticket's kind.
fn kind_free(ts: &[Ticket], machine: usize, k: usize) -> bool {
    ts[k]
        .kind
        .is_none_or(|c| !(0..ts.len()).any(|p| running_at(ts, machine, p) && ts[p].kind == Some(c)))
}

/// Waits, writes a repository, no exclusive ticket at or ahead, its own limit has room, and its
/// kind does not run.
fn has_room(ts: &[Ticket], machine: usize, k: usize) -> bool {
    !ts[k].started
        && ts[k].repo.is_some()
        && (0..=k).all(|q| !ts[q].exclusive)
        && running(ts, machine) < limit(machine, ts[k].requested)
        && kind_free(ts, machine, k)
}

fn priority_allowed(ts: &[Ticket], machine: usize, now: Option<u64>, last: bool) -> bool {
    let others = (0..ts.len()).any(|k| has_room(ts, machine, k) && tier(&ts[k], now) != 0);
    let aged = (0..ts.len()).any(|k| has_room(ts, machine, k) && tier(&ts[k], now) == 1);
    if machine >= 2 {
        !others || others_running(ts, machine) > 0 || running(ts, machine) + 1 < machine
    } else {
        !(last && aged)
    }
}

fn candidate(ts: &[Ticket], machine: usize, now: Option<u64>, last: bool, k: usize) -> bool {
    has_room(ts, machine, k) && (!ts[k].priority || priority_allowed(ts, machine, now, last))
}

fn key(ts: &[Ticket], machine: usize, now: Option<u64>, k: usize) -> (usize, usize, usize) {
    (tier(&ts[k], now), load(ts, machine, now, k), k)
}

fn violations(ts: &[Ticket], machine: usize, now: Option<u64>, last: bool) -> Vec<&'static str> {
    let mut broken = Vec::new();
    let starts: Vec<usize> = (0..ts.len())
        .filter(|&i| may_start(ts, i, machine, now, last))
        .collect();
    let fair: Vec<usize> = starts
        .iter()
        .copied()
        .filter(|&i| !ts[i].exclusive && ts[i].repo.is_some())
        .collect();
    for &i in &starts {
        let t = &ts[i];
        if t.exclusive && i != 0 {
            broken.push("exclusive_only_at_head");
        }
        if (0..i).any(|q| ts[q].exclusive) {
            broken.push("never_passes_exclusive");
        }
        if !t.exclusive && t.repo.is_none() && i >= limit(machine, t.requested) {
            broken.push("legacy_within_position");
        }
    }
    for &i in &fair {
        if running(ts, machine) >= limit(machine, ts[i].requested) || ts[i].started {
            broken.push("within_limit");
        }
        if !kind_free(ts, machine, i) {
            broken.push("one_per_kind");
        }
        if ts[i].priority && !priority_allowed(ts, machine, now, last) {
            broken.push("priority_within_its_share");
        }
        for j in (0..ts.len()).filter(|&j| j != i && candidate(ts, machine, now, last, j)) {
            if key(ts, machine, now, j) < key(ts, machine, now, i) {
                broken.push("least_key_first");
            }
        }
        for a in
            (0..ts.len()).filter(|&a| a != i && has_room(ts, machine, a) && tier(&ts[a], now) == 1)
        {
            if !(ts[i].priority || (tier(&ts[i], now) == 1 && i < a)) {
                broken.push("an_aged_ticket_is_passed_only_by_priority_or_older_aged");
            }
        }
    }
    if fair.len() > 1 {
        broken.push("one_at_a_time");
    }
    // While another ticket waits and none of them runs, the last free slot is not a priority one.
    let others_wait = (0..ts.len()).any(|a| has_room(ts, machine, a) && tier(&ts[a], now) != 0);
    if machine >= 2
        && others_wait
        && others_running(ts, machine) == 0
        && running(ts, machine) + 1 >= machine
        && fair.iter().any(|&i| ts[i].priority)
    {
        broken.push("the_last_slot_goes_to_another_ticket");
    }
    if (0..ts.len()).any(|j| candidate(ts, machine, now, last, j)) && fair.is_empty() {
        broken.push("some_candidate_starts");
    }
    // A ticket whose kind runs waits; a ticket of another kind or of none, with room, still starts.
    let blocked =
        (0..ts.len()).any(|a| !ts[a].started && ts[a].repo.is_some() && !kind_free(ts, machine, a));
    let other = (0..ts.len()).any(|j| {
        has_room(ts, machine, j)
            && tier(&ts[j], now) != 0
            && (0..ts.len()).all(|a| {
                ts[a].started
                    || ts[a].kind.is_none()
                    || ts[a].kind != ts[j].kind
                    || kind_free(ts, machine, a)
            })
    });
    if blocked && other && fair.is_empty() {
        broken.push("kind_does_not_block_others");
    }
    if !ts.is_empty() && ts[0].exclusive && !may_start(ts, 0, machine, now, last) {
        broken.push("head_exclusive_starts");
    }
    broken.sort();
    broken.dedup();
    broken
}

fn main() {
    let count: u64 = std::env::args()
        .nth(1)
        .and_then(|n| n.parse().ok())
        .unwrap_or(200_000);
    let mut rng = Rng(0x2287_1504);
    let mut first: Vec<(&'static str, String)> = Vec::new();
    let now = 7_000_000_000_000_000u64;
    for _ in 0..count {
        let machine = rng.below(6) as usize;
        let tickets: Vec<Ticket> = (0..1 + rng.below(8))
            .map(|_| Ticket {
                exclusive: rng.below(10) == 0,
                started: rng.below(10) < 3,
                repo: [None, Some(0), Some(1), Some(2)][rng.below(4) as usize],
                kind: [None, None, Some(0), Some(1)][rng.below(4) as usize],
                requested: [None, None, Some(0), Some(1), Some(2), Some(9)][rng.below(6) as usize],
                priority: rng.below(4) == 0,
                ages: rng.below(10) < 7,
                enqueued: now - [60, 2 * AGED, AGED, AGED - 1][rng.below(4) as usize],
            })
            .collect();
        let at = if rng.below(7) == 0 { None } else { Some(now) };
        let last = rng.below(2) == 0;
        for name in violations(&tickets, machine, at, last) {
            if !first.iter().any(|(known, _)| *known == name) {
                first.push((
                    name,
                    format!("machine {machine} now {at:?} last {last} tickets {tickets:?}"),
                ));
            }
        }
    }
    if first.is_empty() {
        println!("properties hold on {count} queues");
    }
    for (name, example) in &first {
        println!("broken {name}: {example}");
    }
    std::process::exit(if first.is_empty() { 0 } else { 1 });
}
