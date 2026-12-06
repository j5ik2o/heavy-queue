//! Check the statements of lean/HeavyQueue/Properties.lean on random queues against
//! `decide::may_start`, and print the first queue that breaks each one. It names which property
//! a broken rule (scripts/mutants.py) gives up; the proofs cover every queue.

use heavy_queue::decide::{limit, may_start, Ticket, AGED_TICKS};

struct Rng(u64);

impl Rng {
    fn below(&mut self, n: u64) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0 % n
    }
}

/// `urgent` of Spec.lean, written apart from `decide::is_urgent` so a broken rule cannot change it.
fn is_urgent(t: &Ticket, now: Option<u64>) -> bool {
    t.priority || (t.ages && now.is_some_and(|n| n >= t.enqueued && n - t.enqueued >= 3600 << 22))
}

fn running(ts: &[Ticket], machine: usize) -> usize {
    (0..ts.len()).filter(|&p| ts[p].started || (ts[p].repo.is_none() && p < limit(machine, ts[p].requested))).count()
}

fn repo_load(ts: &[Ticket], machine: usize, t: &Ticket) -> usize {
    (0..ts.len())
        .filter(|&p| ts[p].started || (ts[p].repo.is_none() && p < limit(machine, ts[p].requested)))
        .filter(|&p| t.repo.is_some() && ts[p].repo == t.repo)
        .count()
}

fn candidate(ts: &[Ticket], machine: usize, k: usize) -> bool {
    !ts[k].started && ts[k].repo.is_some() && (0..=k).all(|q| !ts[q].exclusive)
        && running(ts, machine) < limit(machine, ts[k].requested)
}

fn violations(ts: &[Ticket], machine: usize, now: Option<u64>) -> Vec<&'static str> {
    let mut broken = Vec::new();
    let starts: Vec<usize> = (0..ts.len()).filter(|&i| may_start(ts, i, machine, now)).collect();
    let fair: Vec<usize> = starts.iter().copied().filter(|&i| !ts[i].exclusive && ts[i].repo.is_some()).collect();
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
        for j in (0..ts.len()).filter(|&j| j != i && candidate(ts, machine, j)) {
            let (ui, uj) = (is_urgent(&ts[i], now), is_urgent(&ts[j], now));
            if uj && !ui {
                broken.push("urgent_first");
            }
            if ui && uj && j < i {
                broken.push("urgent_in_queue_order");
            }
            let (li, lj) = (repo_load(ts, machine, &ts[i]), repo_load(ts, machine, &ts[j]));
            if !ui && !uj && !(li < lj || (li == lj && i < j)) {
                broken.push("fewest_running_repository_first");
            }
        }
    }
    if fair.len() > 1 {
        broken.push("one_at_a_time");
    }
    if (0..ts.len()).any(|j| candidate(ts, machine, j)) && fair.is_empty() {
        broken.push("some_candidate_starts");
    }
    if !ts.is_empty() && ts[0].exclusive && !may_start(ts, 0, machine, now) {
        broken.push("head_exclusive_starts");
    }
    broken.sort();
    broken.dedup();
    broken
}

fn main() {
    let count: u64 = std::env::args().nth(1).and_then(|n| n.parse().ok()).unwrap_or(200_000);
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
                requested: [None, None, Some(0), Some(1), Some(2), Some(9)][rng.below(6) as usize],
                priority: rng.below(4) == 0,
                ages: rng.below(10) < 7,
                enqueued: now - [60, 2 * AGED_TICKS, AGED_TICKS, AGED_TICKS - 1][rng.below(4) as usize],
            })
            .collect();
        let now = if rng.below(7) == 0 { None } else { Some(now) };
        for name in violations(&tickets, machine, now) {
            if !first.iter().any(|(known, _)| *known == name) {
                first.push((name, format!("machine {machine} now {now:?} tickets {tickets:?}")));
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
