| mutant | change | Lean | Python parity; properties on random queues |
|---|---|---|---|
| M0 | baseline: no change | not run | cases 53000 indices 281429 starts 38274 mismatches 0; properties: none broken |
| M1 | one past the limit: `>=` to `>` in may_start and in has_room | not run | cases 53000 indices 281429 starts 38274 mismatches 9188; properties: within_limit, least_key_first |
| M1a | one past the limit in may_start only (chosen still checks each candidate's limit) | not run | cases 53000 indices 281429 starts 38274 mismatches 0; properties: none broken |
| M2 | the last slot is never used by priority, even when only priority waits | not run | cases 53000 indices 281429 starts 38274 mismatches 3790; properties: some_candidate_starts, least_key_first |
| M2b | a freed slot goes to priority while another ticket waits and none of them runs | not run | cases 53000 indices 281429 starts 38274 mismatches 230; properties: priority_within_its_share, the_last_slot_goes_to_another_ticket |
| M3 | no turns at one slot | not run | cases 53000 indices 281429 starts 38274 mismatches 59; properties: priority_within_its_share |
| M4 | priority and aged tickets in one tier | not run | cases 53000 indices 281429 starts 38274 mismatches 935; properties: least_key_first, an_aged_ticket_is_passed_only_by_priority_or_older_aged, priority_within_its_share, the_last_slot_goes_to_another_ticket |
| M5 | per-repository order in the aged tier | not run | cases 53000 indices 281429 starts 38274 mismatches 42; properties: an_aged_ticket_is_passed_only_by_priority_or_older_aged, least_key_first |
| M6 | ties go to the later ticket | not run | cases 53000 indices 281429 starts 38274 mismatches 5184; properties: least_key_first, an_aged_ticket_is_passed_only_by_priority_or_older_aged |
| M7 | an exclusive ticket no longer stops the order | not run | cases 53000 indices 281429 starts 38274 mismatches 2895; properties: never_passes_exclusive, some_candidate_starts, kind_does_not_block_others |
| M8 | repository load ignored | not run | cases 53000 indices 281429 starts 38274 mismatches 919; properties: least_key_first |
| D1 | the last tier counts the repository's priority tickets too (the rule before msg_b61c9b41b546) | not run | cases 53000 indices 281429 starts 38274 mismatches 71; properties: least_key_first |
| D2 | the priority tier counts only the repository's tickets that are not priority tickets | not run | cases 53000 indices 281429 starts 38274 mismatches 338; properties: least_key_first |
| D3 | running_others_in_repo counts priority tickets | not run | cases 53000 indices 281429 starts 38274 mismatches 71; properties: least_key_first |
| M9 | older copy's ticket one past its position limit | not run | cases 53000 indices 281429 starts 38274 mismatches 5833; properties: legacy_within_position |
| K1 | two of a kind: a ticket whose kind runs may start | not run | cases 53000 indices 281429 starts 38274 mismatches 2645; properties: one_per_kind, least_key_first |
| K2 | a waiting ticket whose kind runs stops the order, as an exclusive ticket does | not run | cases 53000 indices 281429 starts 38274 mismatches 1712; properties: some_candidate_starts, kind_does_not_block_others, least_key_first, an_aged_ticket_is_passed_only_by_priority_or_older_aged |
| K3 | a ticket whose kind runs still counts as waiting (holds the last slot from priority tickets) | not run | cases 53000 indices 281429 starts 38274 mismatches 2001; properties: some_candidate_starts |
| K4 | the kind counts only started tickets, not older copies' tickets inside their limit | not run | cases 53000 indices 281429 starts 38274 mismatches 91; properties: one_per_kind, least_key_first |

Counterexamples (the first mismatch per mutant):

- M1:

```
mixed_queues: reference 0 0 0 0 0 0 rust 0 0 0 0 1 0
  2 100000.0 0 6 0 1 x6f2f62 - - x6275673a2331 0 99940.0 0 0 0 x6f2f61 - - - 1 99940.0 0 0 0 x6f2f61 - - - 1 92800.0 0 0 1 x6f2f61 - 1 - 1 92800.0 0 0 0 x6f2f62 - - x6275673a2331 0 99940.0 0 0 0 - - - - 0 92800.0 0
  broken within_limit: machine 1 now Some(7000000000000000) last false tickets [Ticket { exclusive: false, started: true, repo: Some(0), kind: Some(1), requested: Some(1), priority: true, ages: false, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: Some(1), requested: Some(1), priority: false, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(0), kind: None, requested: Some(1), priority: false, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(0), kind: None, requested: Some(1), priority: false, ages: true, enqueued: 6999984900505600 }]
```
- M2:

```
mixed_queues: reference 0 0 1 0 0 0 0 0 rust 1 0 0 0 0 0 0 0
  2 100000.0 0 8 0 0 x6f2f62 - 2 - 1 92800.0 0 0 0 x6f2f62 - - - 0 99940.0 0 0 0 x6f2f61 - - x6275673a2331 0 92800.0 0 0 0 x6f2f61 - - - 0 92800.0 0 0 0 x6f2f61 - 1 - 1 92800.0 0 0 0 x6f2f62 - - x6275673a2331 0 92800.0 0 0 0 x6f2f62 - - - 0 92800.0 0 0 1 - - 2 - 0 99940.0 0
  broken some_candidate_starts: machine 3 now Some(7000000000000000) last true tickets [Ticket { exclusive: false, started: true, repo: Some(1), kind: None, requested: None, priority: false, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: true, repo: Some(0), kind: Some(1), requested: Some(0), priority: false, ages: false, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(1), kind: None, requested: None, priority: true, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: Some(0), requested: Some(2), priority: true, ages: false, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(1), kind: Some(1), requested: Some(2), priority: true, ages: false, enqueued: 6999984900505601 }]
```
- M2b:

```
mixed_queues: reference 0 0 0 0 0 0 1 0 rust 0 0 0 0 1 0 0 0
  3 100000.0 0 8 0 0 x6f2f61 - - - 0 99940.0 0 0 0 - - 1 - 0 92800.0 0 0 0 x6f2f61 - 2 - 1 99940.0 0 0 1 x6f2f61 - - x6275673a2331 0 99940.0 0 0 0 x6f2f62 - - x6275673a2331 0 99940.0 0 0 0 x6f2f61 - - x6275673a2331 1 92800.0 0 0 0 x6f2f62 - - - 1 92800.0 0 0 1 x6f2f61 - - x6275673a2331 0 99940.0 0
  broken priority_within_its_share: machine 3 now Some(7000000000000000) last false tickets [Ticket { exclusive: false, started: false, repo: Some(2), kind: None, requested: Some(2), priority: false, ages: false, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: Some(0), kind: Some(0), requested: Some(9), priority: false, ages: true, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: None, kind: Some(1), requested: None, priority: true, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: None, requested: None, priority: true, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: None, kind: Some(1), requested: None, priority: false, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: true, repo: Some(2), kind: None, requested: Some(0), priority: true, ages: true, enqueued: 6999969801011200 }]
```
- M3:

```
broad:0: reference 0 1 0 rust 1 0 0
  1 1796567504.5202854 1 3 0 0 x6769746875622e636f6d3a782f79 - - x6275673a2331 1 1796560304.5202854 0 0 0 x6f2f61 - 9 x 1 1796560304.5202854 0 0 0 x6769746875622e636f6d3a782f79 - 2 - 1 1796567444.5202854 0
  broken priority_within_its_share: machine 1 now Some(7000000000000000) last true tickets [Ticket { exclusive: false, started: false, repo: Some(0), kind: Some(0), requested: Some(2), priority: false, ages: true, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: Some(0), kind: None, requested: Some(9), priority: false, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: None, kind: Some(0), requested: None, priority: false, ages: false, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: None, requested: Some(1), priority: true, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: None, kind: None, requested: Some(9), priority: true, ages: false, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: Some(1), kind: None, requested: Some(9), priority: false, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: None, kind: Some(1), requested: Some(0), priority: false, ages: true, enqueued: 6999999999999940 }]
```
- M4:

```
mixed_queues: reference 0 0 1 0 0 0 0 0 rust 1 0 0 0 0 0 0 0
  2 100000.0 0 8 0 0 x6f2f62 - 2 - 1 92800.0 0 0 0 x6f2f62 - - - 0 99940.0 0 0 0 x6f2f61 - - x6275673a2331 0 92800.0 0 0 0 x6f2f61 - - - 0 92800.0 0 0 0 x6f2f61 - 1 - 1 92800.0 0 0 0 x6f2f62 - - x6275673a2331 0 92800.0 0 0 0 x6f2f62 - - - 0 92800.0 0 0 1 - - 2 - 0 99940.0 0
  broken least_key_first: machine 5 now Some(7000000000000000) last false tickets [Ticket { exclusive: false, started: true, repo: None, kind: None, requested: Some(9), priority: false, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: None, requested: None, priority: false, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(0), kind: Some(1), requested: None, priority: true, ages: false, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: Some(1), kind: None, requested: Some(9), priority: false, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(0), kind: None, requested: Some(1), priority: false, ages: true, enqueued: 6999984900505601 }]
```
- M5:

```
broad:0: reference 1 0 0 1 0 0 0 0 rust 0 0 0 1 1 0 0 0
  5 1796568101.0287962 0 8 0 0 x6f2f61 - - - 1 1796560901.0287962 0 0 1 x6f2f61 - -1 - 1 1796568041.0287962 0 0 0 x6f2f61 - - - 1 1796560901.0287962 0 0 1 - - - - 0 1796562002.9641159 0 0 0 x6f2f62 - - x 1 1796560901.0287962 0 0 0 x6f2f61 - 2 - 0 1796566613.9815447 0 0 0 x6f2f62 - 0 - 0 1796564501.0287962 0 0 0 x6f2f63 - - - 1 1796560901.0287962 0
  broken an_aged_ticket_is_passed_only_by_priority_or_older_aged: machine 5 now Some(7000000000000000) last true tickets [Ticket { exclusive: false, started: false, repo: None, kind: Some(0), requested: Some(2), priority: true, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(0), kind: None, requested: None, priority: false, ages: false, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: Some(1), kind: Some(1), requested: None, priority: false, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: Some(0), requested: Some(0), priority: false, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: true, repo: Some(2), kind: Some(0), requested: Some(0), priority: true, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: None, kind: Some(1), requested: None, priority: false, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: Some(1), requested: None, priority: false, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: true, repo: Some(1), kind: None, requested: None, priority: false, ages: true, enqueued: 6999969801011200 }]
```
- M6:

```
mixed_queues: reference 1 0 0 0 0 0 0 0 rust 0 0 1 0 0 0 0 0
  2 100000.0 0 8 0 0 x6f2f62 - - - 0 99940.0 0 0 0 x6f2f61 - - - 0 92800.0 0 0 0 x6f2f62 - - - 0 99940.0 0 0 0 - - 1 - 0 92800.0 0 0 1 x6f2f61 - - - 1 92800.0 0 0 0 - - 2 - 0 92800.0 0 0 0 x6f2f61 - - - 0 99940.0 0 0 0 - - - - 0 92800.0 0
  broken least_key_first: machine 1 now Some(7000000000000000) last false tickets [Ticket { exclusive: false, started: false, repo: Some(1), kind: None, requested: Some(0), priority: false, ages: false, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: None, kind: Some(1), requested: Some(9), priority: true, ages: false, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: Some(1), requested: None, priority: false, ages: false, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: None, requested: Some(0), priority: false, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: None, requested: Some(2), priority: true, ages: false, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: None, kind: None, requested: Some(1), priority: false, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(1), kind: Some(1), requested: Some(9), priority: true, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: None, kind: Some(1), requested: Some(0), priority: true, ages: true, enqueued: 6999969801011200 }]
```
- M7:

```
broad:0: reference 1 0 0 0 0 0 0 0 rust 0 0 0 0 0 1 0 0
  2 1796567791.2921343 1 8 0 0 x6f2f61 - - - 0 1796567796.2921343 0 1 0 x6f2f62 - - - 0 1796567796.2921343 0 0 0 x6f2f61 - 0 - 1 1796567731.2921343 0 1 0 - - -1 - 0 1796567796.2921343 0 0 0 - - 1 - 1 1796564191.292134 0 0 0 x6f2f62 - - x 1 1796564191.2911344 0 0 1 x6f2f63 - - x 1 1796567796.2921343 0 0 0 x6f2f62 - - x 1 1796564191.292134 0
  broken never_passes_exclusive: machine 4 now Some(7000000000000000) last true tickets [Ticket { exclusive: true, started: false, repo: Some(0), kind: None, requested: None, priority: false, ages: false, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(0), kind: None, requested: None, priority: false, ages: false, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: Some(0), kind: None, requested: None, priority: true, ages: false, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: None, kind: None, requested: Some(0), priority: false, ages: false, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: None, kind: None, requested: Some(9), priority: false, ages: false, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: true, repo: Some(0), kind: Some(0), requested: None, priority: false, ages: false, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(0), kind: None, requested: Some(9), priority: false, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(1), kind: None, requested: None, priority: false, ages: true, enqueued: 6999984900505601 }]
```
- M8:

```
mixed_queues: reference 0 0 0 0 0 0 1 rust 0 0 0 1 0 0 0
  5 100000.0 0 7 0 1 x6f2f62 - - - 0 99940.0 0 0 0 x6f2f62 - - - 1 99940.0 0 0 0 x6f2f62 - - - 1 92800.0 0 0 0 x6f2f62 - - x6275673a2331 1 92800.0 0 0 1 x6f2f61 - 2 - 1 92800.0 0 0 1 x6f2f62 - - x6275673a2331 0 99940.0 0 0 0 x6f2f61 - - x6275673a2331 0 99940.0 0
  broken least_key_first: machine 5 now Some(7000000000000000) last true tickets [Ticket { exclusive: false, started: false, repo: Some(0), kind: None, requested: Some(2), priority: false, ages: false, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: true, repo: Some(0), kind: Some(0), requested: None, priority: false, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: Some(1), requested: None, priority: false, ages: true, enqueued: 6999999999999940 }]
```
- D1:

```
mixed_queues: reference 1 0 0 rust 0 0 1
  3 100000.0 0 3 0 0 x6f2f62 - - - 1 99940.0 0 0 1 x6f2f62 - - x6275673a2331 0 92800.0 0 0 0 x6f2f61 - - - 1 99940.0 0
  broken least_key_first: machine 4 now Some(7000000000000000) last true tickets [Ticket { exclusive: false, started: false, repo: Some(0), kind: None, requested: Some(1), priority: false, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: true, repo: Some(1), kind: Some(0), requested: Some(0), priority: true, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(1), kind: None, requested: None, priority: false, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: Some(1), requested: None, priority: false, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: None, requested: Some(0), priority: true, ages: false, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: Some(1), requested: Some(1), priority: false, ages: false, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(1), kind: None, requested: Some(9), priority: false, ages: true, enqueued: 6999999999999940 }]
```
- D2:

```
mixed_queues: reference 0 0 0 0 0 0 1 rust 0 0 0 1 0 0 0
  5 100000.0 0 7 0 1 x6f2f62 - - - 0 99940.0 0 0 0 x6f2f62 - - - 1 99940.0 0 0 0 x6f2f62 - - - 1 92800.0 0 0 0 x6f2f62 - - x6275673a2331 1 92800.0 0 0 1 x6f2f61 - 2 - 1 92800.0 0 0 1 x6f2f62 - - x6275673a2331 0 99940.0 0 0 0 x6f2f61 - - x6275673a2331 0 99940.0 0
  broken least_key_first: machine 5 now Some(7000000000000000) last true tickets [Ticket { exclusive: false, started: true, repo: Some(1), kind: Some(1), requested: None, priority: true, ages: true, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: Some(1), kind: Some(1), requested: Some(0), priority: false, ages: false, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(1), kind: None, requested: None, priority: true, ages: true, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: Some(1), requested: Some(9), priority: false, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(0), kind: None, requested: Some(9), priority: true, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(0), kind: None, requested: Some(1), priority: false, ages: true, enqueued: 6999999999999940 }]
```
- D3:

```
mixed_queues: reference 1 0 0 rust 0 0 1
  3 100000.0 0 3 0 0 x6f2f62 - - - 1 99940.0 0 0 1 x6f2f62 - - x6275673a2331 0 92800.0 0 0 0 x6f2f61 - - - 1 99940.0 0
  broken least_key_first: machine 4 now Some(7000000000000000) last true tickets [Ticket { exclusive: false, started: false, repo: Some(0), kind: None, requested: Some(1), priority: false, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: true, repo: Some(1), kind: Some(0), requested: Some(0), priority: true, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(1), kind: None, requested: None, priority: false, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: Some(1), requested: None, priority: false, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: None, requested: Some(0), priority: true, ages: false, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: Some(1), requested: Some(1), priority: false, ages: false, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(1), kind: None, requested: Some(9), priority: false, ages: true, enqueued: 6999999999999940 }]
```
- M9:

```
mixed_queues: reference 1 0 0 0 rust 1 1 0 0
  1 100000.0 0 4 0 0 - - - - 0 92800.0 0 0 0 - - 2 - 0 99940.0 0 0 1 x6f2f62 - - x6275673a2331 1 99940.0 0 0 0 x6f2f62 - 1 - 1 92800.0 0
  broken legacy_within_position: machine 1 now Some(7000000000000000) last false tickets [Ticket { exclusive: false, started: false, repo: Some(1), kind: None, requested: Some(0), priority: false, ages: false, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: None, kind: Some(1), requested: Some(9), priority: true, ages: false, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: Some(1), requested: None, priority: false, ages: false, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: None, requested: Some(0), priority: false, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: None, requested: Some(2), priority: true, ages: false, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: None, kind: None, requested: Some(1), priority: false, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(1), kind: Some(1), requested: Some(9), priority: true, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: None, kind: Some(1), requested: Some(0), priority: true, ages: true, enqueued: 6999969801011200 }]
```
- K1:

```
kind:8: reference 0 0 0 0 0 rust 0 1 0 0 0
  6 1796567607.3819263 1 5 0 0 x6f2f61 x6c65616e - - 0 1796567547.3819263 0 0 0 x6f2f61 x6c65616e 9 x6275673a2331 1 1796566917.3153405 0 0 1 x6769746875622e636f6d3a782f79 x6c65616e - - 0 1796564007.3819263 0 0 1 x6f2f62 - 0 - 1 1796567612.3819263 0 0 1 x6f2f63 x6c65616e 0 x6275673a2331 1 1796567547.3819263 0
  broken one_per_kind: machine 5 now Some(7000000000000000) last true tickets [Ticket { exclusive: false, started: false, repo: Some(0), kind: Some(0), requested: Some(1), priority: false, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: Some(1), requested: None, priority: false, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: None, requested: Some(0), priority: true, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: true, repo: Some(1), kind: None, requested: None, priority: false, ages: false, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(1), kind: Some(1), requested: None, priority: false, ages: true, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: None, kind: None, requested: Some(1), priority: true, ages: true, enqueued: 6999984900505600 }, Ticket { exclusive: true, started: false, repo: Some(0), kind: None, requested: Some(0), priority: false, ages: true, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: true, repo: Some(2), kind: Some(1), requested: Some(1), priority: false, ages: true, enqueued: 6999969801011200 }]
```
- K2:

```
kind:8: reference 0 1 0 0 0 1 rust 0 1 0 0 0 0
  4 1796568267.1469278 1 6 0 0 x6769746875622e636f6d3a782f79 x6170616c61636865 -1 - 0 1796568207.1469278 0 0 0 - x6c65616e - - 1 1796561067.1469278 0 0 0 - - 1 x 0 1796568272.1469278 0 0 1 x6f2f63 - 1 x6275673a2331 1 1796564667.145928 0 0 0 x6f2f62 x6c65616e -1 - 1 1796568272.1469278 0 0 0 x6f2f63 - - x 0 1796568207.1469278 0
  broken some_candidate_starts: machine 4 now Some(7000000000000000) last false tickets [Ticket { exclusive: false, started: false, repo: None, kind: Some(1), requested: Some(9), priority: false, ages: true, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: Some(1), kind: Some(0), requested: None, priority: false, ages: false, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: true, repo: Some(2), kind: None, requested: Some(1), priority: false, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: false, repo: Some(1), kind: Some(0), requested: None, priority: false, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(1), kind: Some(0), requested: Some(0), priority: false, ages: false, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(1), kind: None, requested: None, priority: false, ages: false, enqueued: 6999984900505601 }, Ticket { exclusive: true, started: true, repo: Some(2), kind: None, requested: Some(9), priority: false, ages: true, enqueued: 6999969801011200 }]
```
- K3:

```
kind:9: reference 1 1 0 0 rust 0 1 0 0
  2 - 0 4 0 0 x6f2f62 - - x6275673a2331 1 1796567680.029632 0 0 0 - x6170616c61636865 - x6275673a2331 1 1796567745.029632 0 0 0 x6f2f63 x6170616c61636865 - - 1 1796564140.0296319 1 0 0 x6f2f61 x6170616c61636865 - - 0 1796561281.3707333 0
  broken some_candidate_starts: machine 2 now Some(7000000000000000) last true tickets [Ticket { exclusive: false, started: false, repo: Some(2), kind: Some(1), requested: Some(1), priority: false, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: true, repo: Some(2), kind: Some(0), requested: Some(1), priority: true, ages: true, enqueued: 6999969801011200 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: Some(1), requested: Some(2), priority: true, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: false, started: false, repo: Some(2), kind: Some(0), requested: Some(1), priority: false, ages: false, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: Some(0), kind: Some(0), requested: None, priority: false, ages: true, enqueued: 6999969801011200 }]
```
- K4:

```
kind:8: reference 0 0 1 0 0 0 0 1 0 rust 0 0 1 1 0 0 0 0 0
  4 1796567751.4540644 1 9 0 0 x6769746875622e636f6d3a782f79 x6170616c61636865 9 - 1 1796565425.3031347 0 0 0 x6f2f63 - 1 - 1 1796561271.932473 0 0 0 - x6170616c61636865 9 x6275673a2331 0 1796567326.25191 0 0 0 x6f2f61 x6170616c61636865 - - 1 1796564151.4530644 0 0 1 - - -1 - 1 1796565381.522092 0 0 1 x6769746875622e636f6d3a782f79 - - x 0 1796567756.4540644 0 0 0 - x6170616c61636865 - x 1 1796560551.4540644 0 0 0 x6769746875622e636f6d3a782f79 - 9 - 1 1796564151.4540641 0 0 0 - x6c65616e - - 0 1796567691.4540644 0
  broken one_per_kind: machine 5 now Some(7000000000000000) last true tickets [Ticket { exclusive: false, started: false, repo: Some(2), kind: None, requested: Some(0), priority: true, ages: true, enqueued: 6999984900505601 }, Ticket { exclusive: false, started: true, repo: Some(2), kind: None, requested: None, priority: false, ages: false, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: None, kind: Some(0), requested: None, priority: false, ages: true, enqueued: 6999984900505600 }, Ticket { exclusive: false, started: false, repo: Some(1), kind: Some(0), requested: None, priority: true, ages: true, enqueued: 6999999999999940 }, Ticket { exclusive: true, started: true, repo: Some(2), kind: Some(1), requested: Some(2), priority: false, ages: true, enqueued: 6999984900505601 }]
```
