| mutant | change | Lean | Python parity; properties on random queues |
|---|---|---|---|
| M0 | baseline: no change | Lean unchanged; proofs hold | cases 23000 indices 123244 starts 18658 mismatches 0; properties: none broken |
| M1 | one past the limit: `>=` to `>` in may_start and `<` to `<=` in chosen | Lean changed; proofs fail: Refine.chosen_loop_spec, Refine.may_start_spec | cases 23000 indices 123244 starts 18658 mismatches 4059; properties: within_limit |
| M1a | one past the limit in may_start only (chosen still checks each candidate's limit) | Lean changed; proofs fail: Refine.may_start_spec | cases 23000 indices 123244 starts 18658 mismatches 0; properties: none broken |
| M1b | one past the limit in chosen only (may_start still checks its own limit) | Lean changed; proofs fail: Refine.chosen_loop_spec | cases 23000 indices 123244 starts 18658 mismatches 741; properties: some_candidate_starts |
| M2 | priority ignored | Lean changed; proofs fail: Refine.is_urgent_spec | cases 23000 indices 123244 starts 18658 mismatches 1067; properties: urgent_in_queue_order, urgent_first |
| M3 | aged tickets skipped: waiting AGED_TICKS no longer makes a ticket urgent | Lean changed; proofs fail: Refine.is_urgent_spec | cases 23000 indices 123244 starts 18658 mismatches 1121; properties: urgent_in_queue_order, urgent_first |
| M4 | ties go to the later ticket | Lean changed; proofs fail: Refine.chosen_loop_spec | cases 23000 indices 123244 starts 18658 mismatches 1003; properties: fewest_running_repository_first |
| M5 | an exclusive ticket no longer stops the fair order | Lean changed; proofs fail: Refine.chosen_loop_spec | cases 23000 indices 123244 starts 18658 mismatches 1406; properties: never_passes_exclusive, some_candidate_starts |
| M6 | repository load ignored | Lean changed; proofs fail: Refine.chosen_loop_spec, Refine.chosen_spec, Refine.running_in_repo_loop_spec, Refine.running_in_repo_spec | cases 23000 indices 123244 starts 18658 mismatches 161; properties: fewest_running_repository_first |
| M7 | older copy's ticket one past its position limit | Lean changed; proofs fail: Refine.may_start_spec | cases 23000 indices 123244 starts 18658 mismatches 3199; properties: legacy_within_position |

Counterexamples (the first mismatch per mutant):

- M1:

```
mixed_queues: python 1 0 0 rust 1 1 0
  1 100000.0 3 0 1 - - - 0 92800.0 0 0 x6f2f61 - - 0 99940.0 0 0 x6f2f61 - - 0 92800.0
  broken within_limit: machine 1 now Some(7000000000000000) tickets [Ticket { exclusive: false, started: false, repo: Some(1), requested: None, priority: false, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: true, started: false, repo: Some(0), requested: Some(0), priority: false, ages: false, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: true, repo: Some(1), requested: Some(1), priority: false, ages: true, enqueued: 6999984900505600 }]
```
- M1b:

```
broad:0: python 0 0 1 0 0 0 rust 0 0 0 0 0 0
  5 1796568083.7767873 6 0 0 x6f2f61 2 - 1 1796564483.776787 0 1 x6f2f62 - - 1 1796564483.7767875 0 0 x6f2f63 - - 0 1796560883.7767873 0 0 x6f2f63 - - 0 1796568023.7767873 0 1 x6769746875622e636f6d3a782f79 1 x 1 1796568088.7767873 0 0 x6f2f63 -1 - 1 1796564483.7777872
  broken some_candidate_starts: machine 4 now Some(7000000000000000) tickets [Ticket { exclusive: false, started: false, repo: Some(1), requested: Some(1), priority: false, ages: true, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: true, repo: Some(2), requested: None, priority: true, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(2), requested: None, priority: false, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(1), requested: None, priority: true, ages: false, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: None, requested: Some(2), priority: false, ages: false, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: None, requested: Some(9), priority: false, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(0), requested: Some(1), priority: true, ages: false, enqueued: 6999984900505601 }, Ticket { exclusive: true, started: false, repo: Some(0), requested: None, priority: false, ages: true, enqueued: 6999984900505601 }]
```
- M2:

```
mixed_queues: python 1 1 1 0 rust 1 0 1 1
  4 100000.0 4 0 0 - - - 0 99940.0 0 0 x6f2f62 - x6275673a2331 0 99940.0 0 1 - - - 0 92800.0 0 0 x6f2f62 - - 1 92800.0
  broken urgent_in_queue_order: machine 3 now Some(7000000000000000) tickets [Ticket { exclusive: false, started: false, repo: Some(1), requested: None, priority: true, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(0), requested: None, priority: false, ages: true, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: None, requested: Some(1), priority: false, ages: false, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: None, requested: Some(1), priority: false, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: None, requested: Some(1), priority: false, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: true, started: false, repo: Some(0), requested: None, priority: true, ages: true, enqueued: 6999999999999940 }]
```
- M3:

```
mixed_queues: python 1 0 0 0 0 0 0 0 rust 0 1 0 0 0 0 0 0
  3 100000.0 8 0 0 x6f2f61 - - 1 92800.0 0 0 x6f2f61 - x6275673a2331 1 99940.0 0 0 x6f2f62 - - 0 99940.0 0 1 x6f2f62 - x6275673a2331 0 99940.0 0 0 x6f2f61 - - 1 99940.0 0 0 - - - 0 99940.0 0 0 x6f2f61 - - 0 99940.0 0 1 x6f2f61 - - 1 92800.0
  broken urgent_in_queue_order: machine 4 now Some(7000000000000000) tickets [Ticket { exclusive: false, started: false, repo: Some(2), requested: Some(1), priority: false, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: true, repo: Some(2), requested: None, priority: false, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(2), requested: None, priority: false, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(2), requested: None, priority: true, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(0), requested: None, priority: false, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: true, repo: Some(2), requested: None, priority: false, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: None, requested: Some(9), priority: false, ages: false, enqueued: 6999969801011200 }]
```
- M4:

```
mixed_queues: python 0 1 0 0 0 0 0 rust 0 0 0 0 1 0 0
  2 100000.0 7 0 1 x6f2f61 - x6275673a2331 0 99940.0 0 0 x6f2f62 - - 0 99940.0 0 0 x6f2f62 - - 0 99940.0 0 0 - - - 0 92800.0 0 0 x6f2f62 - - 1 99940.0 0 0 - - - 0 99940.0 0 0 x6f2f61 - - 0 99940.0
  broken fewest_running_repository_first: machine 3 now Some(7000000000000000) tickets [Ticket { exclusive: false, started: false, repo: Some(1), requested: None, priority: false, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(2), requested: Some(2), priority: false, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(2), requested: Some(9), priority: false, ages: true, enqueued: 6999999999999940 }]
```
- M5:

```
broad:0: python 1 0 0 0 0 0 0 0 rust 0 0 0 0 0 1 0 0
  2 1796567791.2921343 8 0 0 x6f2f61 - - 0 1796567796.2921343 1 0 x6f2f62 - - 0 1796567796.2921343 0 0 x6f2f61 0 - 1 1796567731.2921343 1 0 - -1 - 0 1796567796.2921343 0 0 - 1 - 1 1796564191.292134 0 0 x6f2f62 - x 1 1796564191.2911344 0 1 x6f2f63 - x 1 1796567796.2921343 0 0 x6f2f62 - x 1 1796564191.292134
  broken never_passes_exclusive: machine 3 now Some(7000000000000000) tickets [Ticket { exclusive: false, started: false, repo: Some(2), requested: Some(1), priority: true, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: None, requested: Some(2), priority: false, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: None, requested: Some(1), priority: true, ages: true, enqueued: 6999984900505600 }, Ticket { exclusive: true, started: false, repo: Some(0), requested: Some(0), priority: false, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: true, repo: Some(1), requested: Some(2), priority: false, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(1), requested: None, priority: true, ages: true, enqueued: 6999969801011200 }]
```
- M6:

```
mixed_queues: python 0 0 1 1 0 0 rust 0 1 1 0 0 0
  4 100000.0 6 0 1 x6f2f61 - x6275673a2331 0 99940.0 0 0 x6f2f61 - - 1 99940.0 0 0 - - - 0 99940.0 0 0 x6f2f62 - - 0 92800.0 0 0 x6f2f62 - - 0 92800.0 0 0 x6f2f61 - - 1 99940.0
  broken fewest_running_repository_first: machine 2 now Some(7000000000000000) tickets [Ticket { exclusive: false, started: true, repo: Some(0), requested: None, priority: false, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(0), requested: None, priority: false, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(1), requested: None, priority: false, ages: false, enqueued: 6999984900505600 }]
```
- M7:

```
mixed_queues: python 1 0 0 0 0 0 rust 1 0 0 1 0 0
  3 100000.0 6 0 0 x6f2f62 - x6275673a2331 1 92800.0 0 0 x6f2f61 - x6275673a2331 1 99940.0 0 0 x6f2f62 - x6275673a2331 0 99940.0 0 0 - - - 0 99940.0 0 0 x6f2f61 - - 1 92800.0 0 1 x6f2f62 - - 0 92800.0
  broken legacy_within_position: machine 0 now Some(7000000000000000) tickets [Ticket { exclusive: false, started: false, repo: None, requested: Some(1), priority: false, ages: false, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: None, requested: Some(2), priority: false, ages: false, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: true, repo: Some(2), requested: Some(1), priority: true, ages: true, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: Some(2), requested: Some(0), priority: false, ages: false, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: None, requested: None, priority: false, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: true, started: false, repo: Some(2), requested: Some(0), priority: false, ages: false, enqueued: 6999984900505600 }]
```
