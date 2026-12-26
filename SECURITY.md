# Security

## Reporting a vulnerability

Please do not open a public issue. Use **Report a vulnerability** in the
[Security tab](https://github.com/Osmait/gpuzi/security/advisories/new) of the repository, which only the
maintainer can read. Say what somebody could do with it, and give a file or a small app that shows it.

gpuzi has one maintainer, who does this without a team. You will be answered as soon as possible, and told
when it is fixed. You will be named in the notes of the version, unless you prefer not to be.

## Which versions

Only the newest one gets fixes until 1.0.

## What counts

gpuzi reads things that come from elsewhere, so these matter most:

- Images, drawings, color profiles and fonts that make an app crash, read memory that is not its own, or take
  time or memory without a limit.
- What other programs send: the clipboard, what is dragged, the bus of the desktop, the compositor.
- A secret of the app, or a private text field, that ends in the log, in a recording or in another program.

These are not vulnerabilities, but they are welcome as normal issues:

- An app that stops with a message because it went over a limit that it chose.
- What a debug build does, such as loading code again. It is not for the people who use an app.
