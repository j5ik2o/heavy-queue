| mutant | change | Lean | Python parity; properties on random queues |
|---|---|---|---|
| M0 | baseline: no change | Lean unchanged; proofs hold | not run; properties: not run |
| M5 | per-repository order in the aged tier | Lean changed; proofs fail: Refine.load_spec | not run; properties: not run |
| M8 | repository load ignored | Lean changed; proofs fail: Refine.load_spec, Refine.running_in_repo_loop_spec, Refine.running_in_repo_spec, Refine.running_others_in_repo_loop_spec, Refine.running_others_in_repo_spec | not run; properties: not run |
| D1 | the last tier counts the repository's priority tickets too (the rule before msg_b61c9b41b546) | Lean changed; proofs fail: Refine.load_spec, Refine.running_others_in_repo_loop_spec, Refine.running_others_in_repo_spec | not run; properties: not run |
| D2 | the priority tier counts only the repository's tickets that are not priority tickets | Lean changed; proofs fail: Refine.load_spec, Refine.running_in_repo_loop_spec, Refine.running_in_repo_spec | not run; properties: not run |
| D3 | running_others_in_repo counts priority tickets | Lean changed; proofs fail: Refine.running_others_in_repo_loop_spec | not run; properties: not run |

Counterexamples (the first mismatch per mutant):

