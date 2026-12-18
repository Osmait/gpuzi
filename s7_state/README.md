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
