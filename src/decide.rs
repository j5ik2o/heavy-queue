//! Which waiting ticket may start: `may_start` of check_pr_queue_rules.py, without input or output.
//!
//! Aeneas translates this module to Lean (lean/HeavyQueue/Decide.lean), so it uses only
//! `while` loops over indices, `usize` and `u64`, and no iterators, floats or traits.

/// Time is counted in ticks of 2^-22 seconds. A `time.time()` value at or after 2^30 seconds
/// (2004-01-10) is a multiple of a tick, so the boundary converts it exactly (see `io`).
pub const TICKS_PER_SECOND: u64 = 1 << 22;
/// A ticket that has waited this long starts as a priority ticket does (AGED_SECONDS).
pub const AGED_TICKS: u64 = 3600 * TICKS_PER_SECOND;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Ticket {
    pub exclusive: bool,
    pub started: bool,
    /// The repository, as a number the boundary gives each name; `None` for an older copy's ticket.
    pub repo: Option<usize>,
    pub requested: Option<usize>,
    pub priority: bool,
    pub ages: bool,
    pub enqueued: u64,
}

/// `effective_slots`: the machine-wide limit, lowered by the ticket's own request.
pub fn limit(machine: usize, requested: Option<usize>) -> usize {
    match requested {
        None => machine,
        Some(asked) => {
            if asked < machine {
                asked
            } else {
                machine
            }
        }
    }
}

/// Whether the ticket at `position` counts among the running ones.
pub fn is_running(ticket: &Ticket, position: usize, machine: usize) -> bool {
    if ticket.started {
        return true;
    }
    match ticket.repo {
        None => position < limit(machine, ticket.requested),
        Some(_) => false,
    }
}

pub fn running_count(tickets: &[Ticket], machine: usize) -> usize {
    let mut count = 0;
    let mut position = 0;
    while position < tickets.len() {
        if is_running(&tickets[position], position, machine) {
            count += 1;
        }
        position += 1;
    }
    count
}

/// How many running tickets belong to `repo` (`per_repo[repo]`).
pub fn running_in_repo(tickets: &[Ticket], machine: usize, repo: usize) -> usize {
    let mut count = 0;
    let mut position = 0;
    while position < tickets.len() {
        let ticket = &tickets[position];
        if is_running(ticket, position, machine) {
            match ticket.repo {
                Some(other) => {
                    if other == repo {
                        count += 1;
                    }
                }
                None => {}
            }
        }
        position += 1;
    }
    count
}

pub fn exclusive_before(tickets: &[Ticket], index: usize) -> bool {
    let mut position = 0;
    while position < index {
        if tickets[position].exclusive {
            return true;
        }
        position += 1;
    }
    false
}

/// A priority ticket, or one whose owner ages it and that has waited AGED_TICKS (rank 0).
pub fn is_urgent(ticket: &Ticket, now: Option<u64>) -> bool {
    if ticket.priority {
        return true;
    }
    if !ticket.ages {
        return false;
    }
    match now {
        None => false,
        Some(now) => now >= ticket.enqueued && now - ticket.enqueued >= AGED_TICKS,
    }
}

/// The candidate with the least (rank, position), where rank is 0 for an urgent ticket and
/// otherwise 1 + the running tickets of its repository. Ranks are compared without adding 1.
pub fn chosen(tickets: &[Ticket], machine: usize, now: Option<u64>, running: usize) -> Option<usize> {
    let mut best: Option<usize> = None;
    let mut best_urgent = false;
    let mut best_count = 0;
    let mut position = 0;
    while position < tickets.len() {
        let ticket = &tickets[position];
        if ticket.exclusive {
            break;
        }
        if !ticket.started && running < limit(machine, ticket.requested) {
            match ticket.repo {
                Some(repo) => {
                    let urgent = is_urgent(ticket, now);
                    let count = if urgent { 0 } else { running_in_repo(tickets, machine, repo) };
                    let better = match best {
                        None => true,
                        Some(_) => {
                            if urgent {
                                !best_urgent
                            } else {
                                !best_urgent && count < best_count
                            }
                        }
                    };
                    if better {
                        best = Some(position);
                        best_urgent = urgent;
                        best_count = count;
                    }
                }
                None => {}
            }
        }
        position += 1;
    }
    best
}

/// Whether `tickets[index]` may start now under the machine-wide limit `machine`.
pub fn may_start(tickets: &[Ticket], index: usize, machine: usize, now: Option<u64>) -> bool {
    let own = &tickets[index];
    if own.exclusive {
        return index == 0;
    }
    match own.repo {
        None => index < limit(machine, own.requested) && !exclusive_before(tickets, index),
        Some(_) => {
            let running = running_count(tickets, machine);
            if running >= limit(machine, own.requested) {
                return false;
            }
            match chosen(tickets, machine, now, running) {
                Some(position) => position == index,
                None => false,
            }
        }
    }
}
