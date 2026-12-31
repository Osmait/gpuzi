# ADR 0162: the website is made with Astro

Status: accepted, 2026-12-31. Evidence: `site/README.md`, and the sample of `script_language` in
`tools/tidy_samples.zig`.
Closes: nothing.

## Decision

1. **The website is in `site`, made with Astro**, with two fonts that it serves itself. Those three are its only
   packages, each with its exact version, and what they bring is in `site/package-lock.json`.
2. **Nothing of gpuzi uses that folder.** It is not in the `.paths` of `build.zig.zon`, so who adds gpuzi to an app
   does not download it, and no step of `zig build` needs Node.
3. **Only there may something be written in TypeScript.** The rule `script_language` goes on for the rest, and `tidy`
   does not look at what building the site leaves.
4. **A document is written once.** The site reads the `.md` files of `docs`, and does not have a copy.
5. **It is served by GitHub Pages.** `.github/workflows/site.yml` builds it after each push to `main`. When it does not
   build, the one that was there stays.

## Why

The documents were only on GitHub, where nobody can search in them, and a program that writes code had to find them one
by one. A site needs Markdown with colors in the code, a search and pages that a browser shows at once. A generator of
our own in Zig would be one more program to take care of, which does not make gpuzi better.

## Consequences

- The site is written in another language, and `zig build ci` does not build it. A link of a document that goes nowhere
  is still found by `tidy`, and a page that does not build is found by GitHub after the push.
- Its packages have to be renewed by hand.
- It is in a folder of `osmait.github.io`, and robots only read the `robots.txt` of the first one, so it has none.
