# Phase 0 experiments

Throwaway code that answers questions of `PLAN.md`. This branch is never merged: what stays is the
decision records in `docs/adr` on `main`.

| Directory | Answers |
| --- | --- |
| `s3_s8_update` | S3 and S8, passed |
| `s1_s5_window` | S1 and S5, passed. S1 has a known limit: the far edges lag while resizing |
| `s2_pipeline` | S2, passed with a second round: one pipeline, 64 bytes per instance, GPU memory |
| `s7_state` | S7, passed with a second design: data with its own memory goes beside the state |
| `s4_hot_reload` | S4, passed: a stored handler survives a reload if it keeps a name with the type of its argument |
| `s6_compare` | S6: the apps, the scripts and the versions behind `docs/BENCHMARKS.md` |
| `text_cost` | No code in the plan. Shaping and drawing text fit in the budget of phase 3. Hinting and emoji use the heap |
