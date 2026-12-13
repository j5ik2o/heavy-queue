//! Which waiting ticket may start, without input or output: the tiered rule of 2026-12-07
//! (oracle/tiered_rule.py) with kind tickets (oracle/kind_rule.py). On queues with no kind ticket
//! it answers as the tiered rule, and on queues with no priority ticket and no ticket that waited
//! AGED_TICKS as `may_start` of check_pr_queue_rules.py.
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
    /// The kind (lean, apalache), as a number the boundary gives each name: one of a kind runs at a time.
    pub kind: Option<usize>,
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

/// How many running tickets that are not priority tickets belong to `repo`.
pub fn running_others_in_repo(tickets: &[Ticket], machine: usize, repo: usize) -> usize {
    let mut count = 0;
    let mut position = 0;
    while position < tickets.len() {
        let ticket = &tickets[position];
        if is_running(ticket, position, machine) && !ticket.priority {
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

/// How many running tickets are of `kind`.
pub fn running_of_kind(tickets: &[Ticket], machine: usize, kind: usize) -> usize {
    let mut count = 0;
    let mut position = 0;
    while position < tickets.len() {
        let ticket = &tickets[position];
        if is_running(ticket, position, machine) {
            match ticket.kind {
                Some(other) => {
                    if other == kind {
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

/// Whether no running ticket is of the ticket's kind. A ticket whose kind runs is no candidate and
/// does not count as waiting, so the tickets behind it pass it.
pub fn kind_free(tickets: &[Ticket], machine: usize, ticket: &Ticket) -> bool {
    match ticket.kind {
        None => true,
        Some(kind) => running_of_kind(tickets, machine, kind) == 0,
    }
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

pub const TIER_PRIORITY: usize = 0;
pub const TIER_AGED: usize = 1;
pub const TIER_OTHER: usize = 2;

/// Waited AGED_TICKS, by an owner that ages it.
pub fn is_aged(ticket: &Ticket, now: Option<u64>) -> bool {
    if !ticket.ages {
        return false;
    }
    match now {
        None => false,
        Some(now) => now >= ticket.enqueued && now - ticket.enqueued >= AGED_TICKS,
    }
}

/// The tiers start in order: priority tickets, then tickets that waited AGED_TICKS, then the rest.
pub fn tier(ticket: &Ticket, now: Option<u64>) -> usize {
    if ticket.priority {
        TIER_PRIORITY
    } else if is_aged(ticket, now) {
        TIER_AGED
    } else {
        TIER_OTHER
    }
}

/// A ticket the order may choose, before the priority cap: it waits, writes a repository, its own
/// limit leaves room, and no ticket of its kind runs. The caller stops at the first exclusive ticket.
pub fn has_room(tickets: &[Ticket], ticket: &Ticket, machine: usize, running: usize) -> bool {
    if ticket.started || running >= limit(machine, ticket.requested) {
        return false;
    }
    match ticket.repo {
        Some(_) => kind_free(tickets, machine, ticket),
        None => false,
    }
}

/// How many running tickets are not priority tickets.
pub fn others_running(tickets: &[Ticket], machine: usize) -> usize {
    let mut count = 0;
    let mut position = 0;
    while position < tickets.len() {
        let ticket = &tickets[position];
        if is_running(ticket, position, machine) && !ticket.priority {
            count += 1;
        }
        position += 1;
    }
    count
}

/// The tickets `waiting` looks for: those that waited AGED_TICKS, or all that are not priority tickets.
pub fn sought(level: usize, aged_only: bool) -> bool {
    if aged_only {
        level == TIER_AGED
    } else {
        level != TIER_PRIORITY
    }
}

/// Whether a sought ticket waits with room, ahead of the first exclusive ticket.
pub fn waiting(
    tickets: &[Ticket],
    machine: usize,
    now: Option<u64>,
    running: usize,
    aged_only: bool,
) -> bool {
    let mut position = 0;
    while position < tickets.len() {
        let ticket = &tickets[position];
        if ticket.exclusive {
            return false;
        }
        if has_room(tickets, ticket, machine, running) && sought(tier(ticket, now), aged_only) {
            return true;
        }
        position += 1;
    }
    false
}

/// Whether a priority ticket may take a slot. With two slots or more, the last free slot is kept
/// for a ticket that is not a priority ticket only while such a ticket waits and none of them
/// runs, so at least one of them can run; otherwise priority tickets may use every slot. With
/// one slot, a priority ticket does not start right after a priority start while a ticket that
/// waited AGED_TICKS waits: the two take turns.
pub fn priority_allowed(
    machine: usize,
    running: usize,
    others_running: usize,
    last_priority: bool,
    others_waiting: bool,
    aged_waiting: bool,
) -> bool {
    if machine >= 2 {
        !others_waiting || others_running > 0 || running + 1 < machine
    } else {
        !(last_priority && aged_waiting)
    }
}

/// A priority ticket competes only when priority tickets may take a slot; the others always do.
pub fn eligible(level: usize, allowed: bool) -> bool {
    if level == TIER_PRIORITY {
        allowed
    } else {
        true
    }
}

/// What the order compares inside a tier. The aged tier goes by queue order alone, so that no aged
/// ticket waits forever. The priority tier compares the repository's running tickets; the last tier
/// only those that are not priority tickets, so a repository's own priority tickets do not hold
/// back its other tickets.
pub fn load(tickets: &[Ticket], machine: usize, level: usize, repo: usize) -> usize {
    if level == TIER_AGED {
        0
    } else if level == TIER_PRIORITY {
        running_in_repo(tickets, machine, repo)
    } else {
        running_others_in_repo(tickets, machine, repo)
    }
}

/// The candidate with the least (tier, load, position). Priority tickets are candidates only
/// when `allowed`, and a ticket whose kind runs never is.
pub fn chosen(
    tickets: &[Ticket],
    machine: usize,
    now: Option<u64>,
    running: usize,
    allowed: bool,
) -> Option<usize> {
    let mut best: Option<usize> = None;
    let mut best_tier = 0;
    let mut best_load = 0;
    let mut position = 0;
    while position < tickets.len() {
        let ticket = &tickets[position];
        if ticket.exclusive {
            break;
        }
        if has_room(tickets, ticket, machine, running) {
            match ticket.repo {
                Some(repo) => {
                    let level = tier(ticket, now);
                    if eligible(level, allowed) {
                        let count = load(tickets, machine, level, repo);
                        let better = match best {
                            None => true,
                            Some(_) => {
                                level < best_tier || (level == best_tier && count < best_load)
                            }
                        };
                        if better {
                            best = Some(position);
                            best_tier = level;
                            best_load = count;
                        }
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
/// `last_priority` is whether the decider's last start was a priority ticket.
pub fn may_start(
    tickets: &[Ticket],
    index: usize,
    machine: usize,
    now: Option<u64>,
    last_priority: bool,
) -> bool {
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
            let others = waiting(tickets, machine, now, running, false);
            let aged = waiting(tickets, machine, now, running, true);
            let allowed = priority_allowed(
                machine,
                running,
                others_running(tickets, machine),
                last_priority,
                others,
                aged,
            );
            match chosen(tickets, machine, now, running, allowed) {
                Some(position) => position == index,
                None => false,
            }
        }
    }
}
