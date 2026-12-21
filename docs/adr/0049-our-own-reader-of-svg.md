# ADR 0049: our own reader of SVG

Status: accepted, 2026-12-21. The maintainer chose it over a library.
Closes: nothing.

## Decision

1. **`scene.svg` reads SVG files and draws them, with no new dependency.** `Ui.load_image` takes them
   as it takes PNG files, and `IconFinder.find` finds them, after a PNG of the same place.
2. **A file is read once and drawn at every size.** Reading turns it into words that say its shapes,
   with styles, references and gradients worked out, and that is what an app keeps:
   `ImageLimits.drawings_bytes_max` is for all of them. Reading happens in `load_image`, outside of any
   frame. Drawing happens when the atlas asks for a size that it does not have, as with a letter, and
   it cannot fail.
3. **It draws what icons use:** every shape, lines with joins, ends and dashes, linear and radial
   gradients, groups with opacity, `use`, clips, and style sheets whose selectors name a tag, classes
   and identifiers.
4. **The rest is refused with `error.Unsupported`:** text, images, filters, masks, patterns, markers,
   blending, symbols, drawings inside drawings, selectors that look around a tag, and entities that
   the file defines. An app can then ask `IconFinder.find_png`.
5. **An outline with a mistake is drawn up to the mistake**, as SVG says. Everything else that is not
   right is `error.Damaged`.
6. **Coverage is measured in 16 parts of each pixel.** In each part the area under every edge is
   exact, and the rule of what is inside is applied there.

## Why

- Of the 8,692 different icons of Breeze, Adwaita and hicolor in one desktop, 8,623 are drawn, which
  is 99.2 %. Of the 69 refused, 49 ask for filters.
- Two judges: librsvg 2 in all of them, and Firefox in those that differed. A pixel is far when a
  channel is more than 48 of 255 away. At 22, 32 and 128 pixels, 15, 15 and 61 icons have any pixel
  far from librsvg. In most of the ones compared with Firefox at 22 and 32, ours is the nearer one.
- The libraries weigh 4.8 MB with some 48 others (librsvg), 4 MB (resvg) or 0.1 MB (plutosvg). They ask
  for memory while they run, and ours works in the room that the app reserved at the start.
- Reading takes 16 µs in the middle case and drawing at 32 pixels 21 µs; 99.9 % are drawn below
  0.5 ms. An icon keeps 0.8 KiB in the middle case.
- Refusing is better than leaving out: half of a drawing looks like a mistake of the app, and there is
  often a PNG to show instead.

## Rejected

- **Pixels kept at one size.** Simpler, but blurred after moving to a screen with another scale.
- **One area for each pixel, as FreeType does.** With two edges in one pixel only their sum is known,
  and a thin frame made with the rule `evenodd` came out three times too dark at 22 pixels.

## Consequences

- Two edges on the same place that go in opposite directions still leave a faint line when they fall
  inside of one part of a pixel. One icon of 8,623 shows it.
- Six of the icons take more than 0.5 ms at 32 pixels, up to 2 ms, the first time that they are seen.
- `find` may now return an SVG. An app that reserves no room for drawings has to call `find_png`.
- Files compressed as `.svgz` are not read.
