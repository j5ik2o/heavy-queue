//! Which repository's ticket starts inside a tier: the priority tier compares every running
//! ticket of the repository, the rest compare only the running tickets that are not priority
//! tickets, and the aged tier goes by queue order alone.

use heavy_queue::decide::{may_start, Ticket, AGED_TICKS};

const NOW: u64 = 7_000_000_000_000_000;
const ALPHA: usize = 0;
const OTHER: usize = 1;
const FRESH: usize = 2;

fn ticket(repo: usize) -> Ticket {
    Ticket {
        exclusive: false,
        started: false,
        repo: Some(repo),
        kind: None,
        requested: None,
        priority: false,
        ages: true,
        enqueued: NOW - 60,
    }
}

fn running(repo: usize, priority: bool) -> Ticket {
    Ticket {
        started: true,
        priority,
        ..ticket(repo)
    }
}

fn lean(repo: usize) -> Ticket {
    Ticket {
        kind: Some(0),
        ..ticket(repo)
    }
}

fn starting(tickets: &[Ticket], machine: usize) -> Vec<usize> {
    (0..tickets.len())
        .filter(|&i| !tickets[i].started && may_start(tickets, i, machine, Some(NOW), false))
        .collect()
}

/// alpha runs two priority tickets, another repository runs one plain ticket, one slot is free.
fn busy_with_alpha_priority() -> Vec<Ticket> {
    vec![
        running(ALPHA, true),
        running(ALPHA, true),
        running(OTHER, false),
    ]
}

#[test]
fn alpha_lean_queued_first_passes_a_later_ticket_of_a_repository_running_a_plain_ticket() {
    let mut queue = busy_with_alpha_priority();
    queue.push(lean(ALPHA));
    queue.push(ticket(OTHER));
    assert_eq!(starting(&queue, 4), vec![3]);
}

#[test]
fn alpha_lean_queued_first_passes_a_later_ticket_of_an_idle_repository() {
    let mut queue = busy_with_alpha_priority();
    queue.push(lean(ALPHA));
    queue.push(ticket(FRESH));
    assert_eq!(starting(&queue, 4), vec![3]);
}

#[test]
fn alpha_plain_ticket_queued_first_passes_a_later_ticket_of_a_repository_running_a_plain_ticket() {
    let mut queue = busy_with_alpha_priority();
    queue.push(ticket(ALPHA));
    queue.push(ticket(OTHER));
    assert_eq!(starting(&queue, 4), vec![3]);
}

#[test]
fn a_running_plain_ticket_of_alpha_still_counts_against_its_next_one() {
    let mut queue = vec![
        running(ALPHA, true),
        running(ALPHA, false),
        running(OTHER, false),
    ];
    queue.push(ticket(ALPHA));
    queue.push(ticket(FRESH));
    assert_eq!(starting(&queue, 4), vec![4]);
}

#[test]
fn priority_tickets_still_compare_every_running_ticket_of_their_repository() {
    let mut queue = busy_with_alpha_priority();
    queue.push(Ticket {
        priority: true,
        ..ticket(ALPHA)
    });
    queue.push(Ticket {
        priority: true,
        ..ticket(OTHER)
    });
    assert_eq!(starting(&queue, 4), vec![4]);
}

#[test]
fn aged_tickets_still_go_by_queue_order() {
    let aged = |repo| Ticket {
        enqueued: NOW - AGED_TICKS - 60,
        ..ticket(repo)
    };
    let mut queue = vec![
        running(ALPHA, true),
        running(ALPHA, false),
        running(OTHER, false),
    ];
    queue.push(aged(ALPHA));
    queue.push(aged(FRESH));
    assert_eq!(starting(&queue, 4), vec![3]);
}

#[test]
fn the_last_slot_still_goes_to_a_ticket_that_is_not_a_priority_one() {
    let mut queue = vec![
        running(ALPHA, true),
        running(ALPHA, true),
        running(OTHER, true),
    ];
    queue.push(Ticket {
        priority: true,
        ..ticket(ALPHA)
    });
    queue.push(lean(ALPHA));
    assert_eq!(starting(&queue, 4), vec![4]);
}

#[test]
fn a_second_lean_ticket_still_waits_while_one_runs() {
    let mut queue = vec![
        Ticket {
            started: true,
            ..lean(OTHER)
        },
        running(ALPHA, true),
    ];
    queue.push(lean(ALPHA));
    queue.push(ticket(FRESH));
    assert_eq!(starting(&queue, 4), vec![3]);
}
