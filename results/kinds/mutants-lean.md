| mutant | change | Lean | Python parity; properties on random queues |
|---|---|---|---|
| M0 | baseline: no change | Lean unchanged; proofs hold | not run; properties: not run |
| M1 | one past the limit: `>=` to `>` in may_start and in has_room | Lean changed; proofs fail: Refine.has_room_spec, Refine.may_start_spec | not run; properties: not run |
| K1 | two of a kind: a ticket whose kind runs may start | Lean changed; proofs fail: Refine.kind_free_spec, Refine.running_of_kind_loop_spec, Refine.running_of_kind_spec | not run; properties: not run |
| K2 | a waiting ticket whose kind runs stops the order, as an exclusive ticket does | Lean changed; proofs fail: Refine.chosen_loop_spec | not run; properties: not run |
| K3 | a ticket whose kind runs still counts as waiting (holds the last slot from priority tickets) | Lean changed; proofs fail: Refine.waiting_loop_spec | not run; properties: not run |
| K4 | the kind counts only started tickets, not older copies' tickets inside their limit | Lean changed; proofs fail: Refine.running_of_kind_loop_spec, Refine.running_of_kind_spec | not run; properties: not run |

Counterexamples (the first mismatch per mutant):

