# S2: one pipeline, or one per primitive?

## The rule, written before measuring

The plan says "chosen by CPU and GPU" without a number, so this is the number.

**One pipeline wins unless the best split is faster by more than 0.30 ms at p99, in CPU or in GPU, in
any scene.** That is 5% of a frame at 165 Hz. The tie goes to one pipeline because it keeps the paint
order without any extra code.

Everything is drawn offscreen at 1920 x 1080. Each frame writes all the instances again, which is the
worst case: the framework will write only what changed.

| Variant | Draws | Bytes per instance |
| --- | --- | --- |
| `single` | One. The fragment shader looks at `kind` | 96 |
| `runs` | One per run of the same kind, in paint order: 6,000 | 64 rectangle, 48 glyph |
| `layers` | Two: all rectangles, then all glyphs. Only valid when no rectangle covers a glyph | 64 and 48 |

| Scene | Contents |
| --- | --- |
| `list` | 3,000 rows: a rounded rectangle with a border and 10 glyphs each. 33,000 instances |
| `panels` | The same over 60 large panels with a shadow, which punish the fragment shader |

The three variants must give the same image, or the measurement is void. Variants take turns every few
frames, so a change in the clock of the GPU affects all of them. Frames are paced at 165 Hz, because a
GPU that never rests runs at a higher clock than it would in an app.

## Second round, written after seeing the first

In the first round one pipeline lost: `layers` was 0.35 to 0.37 ms faster at p99 on the GPU. The limit
stays at 0.30 ms. This round asks why, with two changes that were not in the original comparison:

- `compact`: still one pipeline, with 64 bytes per instance. The texture coordinates share their place
  with the border color, and the kind goes in the unused field.
- `local`: every variant writes its instances straight into the memory of the GPU instead of the memory
  of the machine.

The guess: the time goes into reading the instances over PCIe and not into the branch of the shader. If
so, `compact` and `local` will close the gap. If they do not, the pipelines are split.
