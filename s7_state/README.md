# S7: is the rule without pointers comfortable?

## The rule, written before the code

The plan accepts the rule if "the three cases are written without detours compared with the same version
with slices". A detour is any of these, in the code of the app:

1. A copy of data that the slices version does not make.
2. A limit that a user of the app would notice and that the slices version does not have.
3. An index or handle that the app has to translate by hand in more than one place.
4. More than 25% more lines than the slices version of the same case.

**Accepted** if no case has a detour of kind 1, 2 or 3 and none exceeds the lines. If only one case
fails, the default stays and the way out that the plan describes has to solve that case without detours.
Otherwise the default changes.

Both versions of a case pass the same test. The slices version is written as a careful Zig programmer
would: it owns its memory and frees it. Lines are counted without blanks, comments and tests.

| Case | What it must do |
| --- | --- |
| Form | Edit three texts of any length, validate them, and restore an earlier state |
| List | Filter and select among 100,000 records that belong to the app; the selection survives a filter |
| Request | An answer arrives after the view that asked for it was destroyed, and its place was reused |

"Comfortable" is a judgment. These counts make it less arbitrary, but the person who decides should read
the code of both versions.

## First round: it does not pass

| Case | Rule | Slices | Difference | Detours |
| --- | --- | --- | --- | --- |
| Form, by default (`form_rule`) | 31 lines | 50 | -38% | Kind 2: one budget for all the texts |
| Form, with the way out (`form_data`) | 60 | 50 | +20% | None |
| List (`list_rule`) | 49 | 38 | +29% | Kind 4: more than 25% longer |
| Request (`request_rule`) | 32 | 42 | -24% | None |

Two cases fail, so by the rule above the design of the plan does not stand as it is. `Pool.get` was not
counted as translating a handle by hand, because the framework does it; a stricter reader would add a
detour of kind 3 to the request.

What the list pays for is not the lack of pointers. It is keeping a handle to data that belongs to it
alone: a pool with one slot, creating it, and looking it up.

## Second round, written after seeing the first

The same rule applies to a changed design. An entity has two parts:

- `state`: no pointers, checked by the compiler. The framework copies, saves and restores it.
- Anything else: data with its own memory, owned by the entity, next to the state. It is not restored
  unless the app says how. A handle is only for naming another entity.

The form has to accept texts of any length, so it keeps them as data. The request does not change.

## Second round: it passes

| Case | Data beside the state | Slices | Difference | Detours |
| --- | --- | --- | --- | --- |
| Form (`form_beside`) | 52 lines | 52 | 0% | None |
| List (`list_beside`) | 39 | 38 | +3% | None |
| Request (`request_rule`) | 32 | 42 | -24% | None |

The lines of the form went from 50 to 52 in both versions, and from 60 to 62 in `form_data`, when a long
line was split. That changes no conclusion.

What each case says:

- **Request:** the best argument for handles. The slices version needs each side to warn the other
  before it dies. Without that line it writes to freed memory, as an injected fault showed.
- **List:** costs the same. The selection is an index, so it can be copied and saved.
- **Form:** with texts of any length the rule gives nothing. The code is the same as with slices, and the
  app writes how to save them. With a budget for all the texts (`form_rule`) it has 31 lines, and saving
  and restoring cost nothing to the app. The framework has to offer that as the usual choice.

Five injected faults were caught: stale handles accepted, a saved text not kept, a request not warned, a
restore without a copy, and a slice in the state. The last one does not compile, and the error names
the field.

```sh
zig test src/cases.zig
```

Not tried: an editor, an image viewer, hot reload, and whether other people find it comfortable.
