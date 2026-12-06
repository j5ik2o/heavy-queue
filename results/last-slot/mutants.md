| mutant | change | Lean | Python parity; properties on random queues |
|---|---|---|---|
| M0 | baseline: no change | Lean unchanged; proofs hold | cases 39000 indices 207299 starts 28115 mismatches 0; properties: none broken |
| M1 | one past the limit: `>=` to `>` in may_start and `<` to `<=` in chosen | Lean changed; proofs fail: Refine.chosen_loop_spec, Refine.may_start_spec | cases 39000 indices 207299 starts 28115 mismatches 7221; properties: within_limit |
| M1a | one past the limit in may_start only (chosen still checks each candidate's limit) | Lean changed; proofs fail: Refine.may_start_spec | cases 39000 indices 207299 starts 28115 mismatches 0; properties: none broken |
| M2 | the last slot is never used by priority, even when only priority waits | Lean changed; proofs fail: Refine.priority_allowed_spec | cases 39000 indices 207299 starts 28115 mismatches 1582; properties: least_key_first, some_candidate_starts |
| M2b | a freed slot goes to priority while another ticket waits and none of them runs | Lean changed; proofs fail: Refine.priority_allowed_spec | cases 39000 indices 207299 starts 28115 mismatches 220; properties: priority_within_its_share, the_last_slot_goes_to_another_ticket |
| M3 | no turns at one slot | Lean changed; proofs fail: Refine.priority_allowed_spec | cases 39000 indices 207299 starts 28115 mismatches 57; properties: priority_within_its_share |
| M4 | priority and aged tickets in one tier | Lean changed; proofs fail: Refine.tier_spec | cases 39000 indices 207299 starts 28115 mismatches 769; properties: least_key_first, an_aged_ticket_is_passed_only_by_priority_or_older_aged, priority_within_its_share, the_last_slot_goes_to_another_ticket |
| M5 | per-repository order in the aged tier | Lean changed; proofs fail: Refine.load_spec | cases 39000 indices 207299 starts 28115 mismatches 41; properties: an_aged_ticket_is_passed_only_by_priority_or_older_aged, least_key_first |
| M6 | ties go to the later ticket | Lean changed; proofs fail: Refine.chosen_loop_spec | cases 39000 indices 207299 starts 28115 mismatches 4423; properties: least_key_first, an_aged_ticket_is_passed_only_by_priority_or_older_aged |
| M7 | an exclusive ticket no longer stops the order | Lean changed; proofs fail: Refine.chosen_loop_spec | cases 39000 indices 207299 starts 28115 mismatches 2125; properties: never_passes_exclusive, some_candidate_starts |
| M8 | repository load ignored | Lean changed; proofs fail: Refine.load_spec, Refine.running_in_repo_loop_spec, Refine.running_in_repo_spec | cases 39000 indices 207299 starts 28115 mismatches 878; properties: least_key_first |
| M9 | older copy's ticket one past its position limit | Lean changed; proofs fail: Refine.may_start_spec | cases 39000 indices 207299 starts 28115 mismatches 4307; properties: legacy_within_position |

Counterexamples (the first mismatch per mutant):

- M0:

```
plain cases 5442, where the tiered reference differs from the pinned rule: 0
```
- M1:

```
plain cases 5442, where the tiered reference differs from the pinned rule: 0
mixed_queues: reference 0 0 0 0 0 0 rust 0 0 0 0 1 0
  broken within_limit: machine 2 now Some(7000000000000000) last true tickets [Ticket { exclusive: false, started: false, repo: None, requested: Some(0), priority: true, ages: false, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: None, requested: Some(1), priority: false, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(1), requested: Some(1), priority: false, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(2), requested: Some(0), priority: false, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: true, started: false, repo: None, requested: None, priority: false, ages: true, enqueued: 6999999999999940 }]
```
- M1a:

```
plain cases 5442, where the tiered reference differs from the pinned rule: 0
```
- M2:

```
plain cases 5442, where the tiered reference differs from the pinned rule: 0
mixed_queues: reference 0 0 1 0 0 0 0 0 rust 1 0 0 0 0 0 0 0
  broken least_key_first: machine 3 now Some(7000000000000000) last false tickets [Ticket { exclusive: false, started: false, repo: Some(1), requested: Some(9), priority: true, ages: false, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: true, repo: Some(2), requested: None, priority: false, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: true, repo: Some(0), requested: Some(1), priority: false, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(0), requested: None, priority: false, ages: true, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: Some(0), requested: Some(1), priority: false, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(0), requested: Some(1), priority: false, ages: true, enqueued: 6999984900505600 }]
```
- M2b:

```
plain cases 5442, where the tiered reference differs from the pinned rule: 0
mixed_queues: reference 0 0 0 0 0 0 1 0 rust 0 0 0 0 1 0 0 0
  broken priority_within_its_share: machine 2 now Some(7000000000000000) last true tickets [Ticket { exclusive: false, started: false, repo: Some(1), requested: None, priority: false, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(1), requested: Some(2), priority: false, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: true, repo: None, requested: Some(9), priority: true, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(0), requested: Some(9), priority: true, ages: false, enqueued: 6999984900505601 }]
```
- M3:

```
plain cases 5442, where the tiered reference differs from the pinned rule: 0
broad:0: reference 0 1 0 rust 1 0 0
  broken priority_within_its_share: machine 1 now Some(7000000000000000) last true tickets [Ticket { exclusive: false, started: false, repo: Some(0), requested: Some(2), priority: false, ages: false, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(2), requested: Some(0), priority: false, ages: true, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: Some(0), requested: None, priority: true, ages: false, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: Some(1), requested: Some(2), priority: false, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(2), requested: Some(2), priority: false, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(1), requested: None, priority: false, ages: true, enqueued: 6999984900505601 }]
```
- M4:

```
plain cases 5442, where the tiered reference differs from the pinned rule: 0
mixed_queues: reference 0 0 1 0 0 0 0 0 rust 1 0 0 0 0 0 0 0
  broken least_key_first: machine 5 now Some(7000000000000000) last true tickets [Ticket { exclusive: false, started: false, repo: Some(0), requested: Some(2), priority: false, ages: true, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: Some(0), requested: None, priority: true, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(1), requested: Some(0), priority: false, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(2), requested: None, priority: false, ages: true, enqueued: 6999984900505601 }]
```
- M5:

```
plain cases 5442, where the tiered reference differs from the pinned rule: 0
broad:0: reference 1 0 0 1 0 0 0 0 rust 0 0 0 1 1 0 0 0
  broken an_aged_ticket_is_passed_only_by_priority_or_older_aged: machine 2 now Some(7000000000000000) last true tickets [Ticket { exclusive: false, started: true, repo: Some(1), requested: None, priority: false, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(1), requested: Some(2), priority: false, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: None, requested: Some(9), priority: false, ages: false, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(2), requested: Some(9), priority: false, ages: true, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: None, requested: None, priority: false, ages: false, enqueued: 6999984900505600 }]
```
- M6:

```
plain cases 5442, where the tiered reference differs from the pinned rule: 0
mixed_queues: reference 1 0 0 0 0 0 0 0 rust 0 0 1 0 0 0 0 0
  broken least_key_first: machine 4 now Some(7000000000000000) last false tickets [Ticket { exclusive: false, started: false, repo: Some(1), requested: None, priority: true, ages: true, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: None, requested: None, priority: false, ages: true, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: Some(1), requested: Some(2), priority: false, ages: false, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(0), requested: Some(1), priority: true, ages: false, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(0), requested: None, priority: true, ages: true, enqueued: 6999984900505601 }]
```
- M7:

```
plain cases 5442, where the tiered reference differs from the pinned rule: 0
broad:0: reference 1 0 0 0 0 0 0 0 rust 0 0 0 0 0 1 0 0
  broken never_passes_exclusive: machine 5 now Some(7000000000000000) last false tickets [Ticket { exclusive: false, started: false, repo: Some(0), requested: Some(0), priority: true, ages: false, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: None, requested: None, priority: false, ages: false, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: Some(0), requested: None, priority: false, ages: false, enqueued: 6999984900505601 }, Ticket { exclusive: true, started: true, repo: Some(2), requested: Some(9), priority: false, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: true, repo: Some(0), requested: Some(9), priority: true, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(2), requested: None, priority: false, ages: false, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: Some(0), requested: None, priority: false, ages: true, enqueued: 6999969801011200 }]
```
- M8:

```
plain cases 5442, where the tiered reference differs from the pinned rule: 0
mixed_queues: reference 0 0 0 0 0 0 1 rust 0 0 0 1 0 0 0
  broken least_key_first: machine 4 now Some(7000000000000000) last false tickets [Ticket { exclusive: false, started: true, repo: Some(2), requested: Some(2), priority: true, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(2), requested: None, priority: false, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: true, repo: Some(2), requested: Some(0), priority: true, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(0), requested: Some(0), priority: false, ages: false, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(1), requested: Some(9), priority: false, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: true, repo: Some(2), requested: Some(0), priority: false, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(0), requested: Some(9), priority: false, ages: true, enqueued: 6999999999999940 }]
```
- M9:

```
plain cases 5442, where the tiered reference differs from the pinned rule: 0
mixed_queues: reference 1 0 0 0 rust 1 1 0 0
  broken legacy_within_position: machine 2 now Some(7000000000000000) last true tickets [Ticket { exclusive: false, started: false, repo: None, requested: Some(0), priority: true, ages: false, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: None, requested: Some(1), priority: false, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(1), requested: Some(1), priority: false, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(2), requested: Some(0), priority: false, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: true, started: false, repo: None, requested: None, priority: false, ages: true, enqueued: 6999999999999940 }]
```
