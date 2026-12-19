# ADR 0007: what the GPU layer depends on

Status: accepted, 2026-12-18. Evidence: `s1_s5_window` and `s2_pipeline` in the `phase-0` branch.
Closes: nothing.

## Decision

1. vulkan-zig generates the bindings from the Khronos registry. Both are pinned by hash.
2. `glslc` compiles the shaders during the build. It has to be installed.
3. `src/gpu` never links Vulkan. It receives `vkGetInstanceProcAddr` from its caller.
4. Reference images come from a software driver, with a tolerance of 2 in each channel.

## Why

- Writing the bindings by hand means thousands of lines that nobody would review. vulkan-zig turns
  each result code into a Zig error, and S5 showed that it works with Zig 0.17.1.
- Committing compiled shaders would hide from a review what they do, and they could disagree with
  their source.
- With the loader as a parameter, a test can replace the whole driver by one that fails on demand.
- A software driver gives the same picture on every machine. Two GPUs may round differently, and 2 of
  255 cannot be seen.

## Consequences

- On Zig 0.17 vulkan-zig comes from a compatibility branch. Moving to 0.18 means changing the pin.
- Whoever builds gpuzi needs `glslc`, also when gpuzi is only a dependency of their project. If that
  turns out to be a burden, publish the compiled shaders with each version.
- Checking the images needs the Khronos validation layer and a software driver such as lavapipe.
