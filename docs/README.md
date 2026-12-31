# The documents of gpuzi

| To | Read |
| --- | --- |
| Make an app | [guide](guide/README.md): eleven pages, from an empty folder to a package |
| Move an app to a newer version | [migrating.md](migrating.md), and [the changelog](../CHANGELOG.md) |
| Choose between frameworks | [BENCHMARKS.md](BENCHMARKS.md), with what gpuzi loses |
| See every public name | [api.txt](api.txt), which a tool writes |
| Change the website | [site](../site/README.md), which shows these documents |
| Send a change | [CONTRIBUTING.md](../CONTRIBUTING.md), and then [AGENTS.md](../AGENTS.md) |
| Know where things are | [ARCHITECTURE.md](ARCHITECTURE.md): the layers and what each may use |
| Write code that passes | [STYLE.md](STYLE.md) |
| Know what is checked | [TESTING.md](TESTING.md) |
| Know why something is as it is | [adr](adr): a record for each decision, with what was measured or tried |

## Systems that are being tried

| System | What works and what does not |
| --- | --- |
| macOS | [macos/REPORT.md](macos/REPORT.md), whose first part is how it is today |
| X11 | [ADR 0134](adr/0134-x11.md) |
| Windows | [ADR 0141](adr/0141-windows.md) |

## How it was built

These are kept as they were written, and are not needed to use gpuzi or to change it.

- [PLAN.md](../PLAN.md) is the plan that it was built from, with what 1.0 still needs.
- [phases](phases) has a page for each phase, to open in a browser, and [budgets](budgets) what each was
  expected to cost.
- [macos](macos) has the plan, the decisions and the state of the port to macOS.
- [evidence](../evidence/README.md) has what a person measured or saw.
