# The website of gpuzi

Made with [Astro](https://astro.build), and only here: building gpuzi or an app with it needs nothing of this
folder ([ADR 0162](../docs/adr/0162-the-website-is-made-with-astro.md)). You need Node 22.23.4 or newer.

```sh
npm ci --ignore-scripts
npm run dev      # http://localhost:4321/gpuzi/, and it follows what you change
npm run build    # writes dist
```

## Where things come from

- **The documents are the ones of [docs](../docs).** Change them there. `src/lib/docs.ts` says which ones the site
  has, and turns their links into links of the site or of GitHub. The build fails when one goes nowhere.
- The order of the guide and what each page is about come from the table of
  [docs/guide/README.md](../docs/guide/README.md), and the versions from `build.zig.zon`.
- The code of the first page is a part of [examples/guide/first.zig](../examples/guide/first.zig). The build fails
  when that program no longer has one of its lines.
- `src/films` has real windows of the examples, on Linux at twice the size. A film is the first picture, a second
  image with only the parts that changed in each step, and a `.json` that says where each part goes. The one of
  the menus has a step for each line of its test in
  [examples/guide/menus.zig](../examples/guide/menus.zig), and the build fails when their numbers differ.

## For programs that read it

In the folder of the site, `/llms.txt` lists every page, `/llms-full.txt` has all of them, and each page is also Markdown: `/docs/model/` is
`/docs/model.md`. The pages do not show it, because it is not for a person.

## Rules

- It has no times and names no other framework, except that the model is inspired by GPUI.
- It is in <https://osmait.github.io/gpuzi/>, and
  [site.yml](../.github/workflows/site.yml) puts it there after each push to `main`. To have it somewhere else,
  `SITE_URL` says its address, with a slash at the end. An address inside of the site goes through `at` of
  `src/lib/place.ts`.
