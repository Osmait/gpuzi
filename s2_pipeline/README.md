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

## Result

**One pipeline, with 64 bytes per instance, written into the memory of the GPU.** RTX 5060 Ti, driver
620.85.02, fast mode, 165 Hz. Microseconds at p99; `results.txt` has the rest.

| | GPU, `list` | GPU, `panels` | CPU, `list` | CPU, `panels` |
| --- | --- | --- | --- | --- |
| Round 1: `single` | 767 | 1,035 | 281 | 397 |
| Round 1: `layers` | 417 | 661 | 311 | 301 |
| GPU memory: `compact` | 97 to 122 | 528 to 558 | 447 to 577 | 441 to 575 |
| GPU memory: `layers` | 90 to 116 | 495 to 525 | 341 to 396 | 361 to 433 |
| GPU memory: `runs` | 514 to 526 | 908 to 921 | 2,571 to 2,770 | 2,389 to 2,773 |

- The guess was right. With the instances in the memory of the GPU the worst difference there is 0.04 ms,
  so the branch costs almost nothing. The time went into reading over PCIe.
- `compact` is at most 0.23 ms slower on the CPU than `layers`, in three runs. That passes, and only
  when all 33,000 instances are written in a frame.
- In the memory of the machine `compact` failed once out of two runs: 0.31 ms on the GPU in `panels`.
  Where the memory of the GPU cannot be mapped, this choice is slower.
- `single`, with 96 bytes, also fails with GPU memory: 0.44 ms on the CPU in one run.
- Splitting in paint order costs 6,000 changes of pipeline: 1.7 ms of CPU. `layers` avoids them but
  needs to prove that nothing overlaps.

All variants gave the same image, byte for byte, with no messages from the validation layers.

Not tried: other GPUs, Mesa, a third kind of primitive, real text, and glyphs of realistic size.

## Repeat it

```sh
zig build -Doptimize=fast
./zig-out/bin/pipeline 50 paced local
S1_VALIDATION=1 ./zig-out/bin/pipeline 1 unpaced local
```
