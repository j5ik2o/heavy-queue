//! One decider pass over random queues of ticket files: afterwards no ticket whose owner waits
//! for the decider is left chosen without its marker, the pass started nothing past the limit, and
//! it started no ticket of a kind that already ran or that it had just started.

use std::collections::HashSet;
use std::fs::File;
use std::path::PathBuf;

use heavy_queue::decider::{decisions, now_seconds, Decider, Queue};
use heavy_queue::tickets::live_tickets;

struct Rng(u64);

impl Rng {
    fn below(&mut self, n: u64) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0 % n
    }
}

fn running(tickets: &[heavy_queue::tickets::TicketFile], machine: usize) -> usize {
    tickets
        .iter()
        .enumerate()
        .filter(|(p, t)| {
            let limit = t
                .requested
                .map_or(machine, |r| (r.max(0) as usize).min(machine));
            t.started || (t.repo.is_none() && *p < limit)
        })
        .count()
}

#[test]
fn a_pass_leaves_no_decider_ticket_chosen_and_starts_nothing_past_the_limit() {
    let mut rng = Rng(0x2289);
    let root = std::env::temp_dir().join(format!("heavy-queue-pass-{}", std::process::id()));
    for round in 0..400 {
        let dir: PathBuf = root.join(round.to_string());
        std::fs::create_dir_all(&dir).unwrap();
        let config = dir.join("slots");
        let machine = 1 + rng.below(4) as usize;
        std::fs::write(&config, format!("{machine}\n")).unwrap();
        let queue = Queue {
            dir: dir.clone(),
            config,
            stall: Default::default(),
        };
        let mut held: Vec<File> = Vec::new();
        let now = now_seconds();
        for number in 0..1 + rng.below(8) {
            let repo = ["null", "\"o/a\"", "\"o/b\"", "\"o/c\""][rng.below(4) as usize];
            let requested = ["null", "null", "1", "2"][rng.below(4) as usize];
            let priority = ["null", "null", "\"bug:#1\""][rng.below(3) as usize];
            let kind = ["null", "null", "\"lean\"", "\"apalache\""][rng.below(4) as usize];
            let exclusive = rng.below(10) == 0;
            let decider = repo != "null" && rng.below(3) > 0;
            let waited = [5.0, 7200.0][rng.below(2) as usize];
            let name = format!("{number:020}-{}.ticket", 100 + number);
            let path = dir.join(&name);
            std::fs::write(&path, format!(
                r#"{{"pid": {}, "worktree": "/w", "enqueued": {}, "exclusive": {exclusive}, "requested": {requested}, "repo": {repo}, "kind": {kind}, "priority": {priority}, "ages": true, "decider": {decider}}}"#,
                100 + number, now - waited,
            )).unwrap();
            if rng.below(4) == 0 {
                File::create(dir.join(format!("{name}.started"))).unwrap();
            }
            let handle = File::open(&path).unwrap();
            handle.lock().unwrap();
            held.push(handle);
        }
        let before = live_tickets(&dir);
        // The boundary keeps the premise of the starvation argument: no kind ticket is a priority one.
        assert!(
            before
                .iter()
                .all(|t| t.kind.is_none() || t.priority.is_none()),
            "round {round}: a kind ticket kept its priority"
        );
        let pass = Decider::default().pass(&queue).unwrap();
        let after = live_tickets(&dir);
        let decided = decisions(
            &after,
            machine,
            now_seconds(),
            &HashSet::new(),
            heavy_queue::decider::last_priority(&queue),
        );
        for (t, starts) in after.iter().zip(&decided) {
            assert!(
                !(t.decider && !t.started && *starts),
                "round {round}: {} left chosen without a marker",
                t.name
            );
        }
        let fair_grants = pass
            .granted
            .iter()
            .filter(|g| after.iter().any(|t| &&t.name == g && !t.exclusive))
            .count();
        if fair_grants > 0 {
            assert!(
                running(&after, machine) <= running(&before, machine).max(machine),
                "round {round}: past the limit"
            );
        }
        for kind in ["lean", "apalache"] {
            let fair_of_kind = |ts: &[heavy_queue::tickets::TicketFile]| {
                ts.iter()
                    .enumerate()
                    .filter(|(p, t)| {
                        let limit = t
                            .requested
                            .map_or(machine, |r| (r.max(0) as usize).min(machine));
                        t.kind.as_deref() == Some(kind)
                            && (t.started || (t.repo.is_none() && *p < limit))
                    })
                    .count()
            };
            let granted = pass
                .granted
                .iter()
                .filter(|g| {
                    after
                        .iter()
                        .any(|t| &&t.name == g && !t.exclusive && t.kind.as_deref() == Some(kind))
                })
                .count();
            assert!(
                granted <= 1,
                "round {round}: {granted} tickets of {kind} started in one pass"
            );
            if granted == 1 {
                assert_eq!(
                    fair_of_kind(&before),
                    0,
                    "round {round}: a {kind} ticket started while one ran"
                );
            }
        }
        drop(held);
    }
    std::fs::remove_dir_all(&root).unwrap();
}
