# mcmetal-ios (scaffold)

Fresh iOS host layer + build pipeline. NOT a port of Cadence's native lib (no source available).

- `src/host.mm`: CAMetalLayer, CADisplayLink, MTLDevice capability queries (replaces AppKit/CVDisplayLink/IOKit).
- `shaders/`: Cadence .metal files (Apache-2.0, derived from mcopt; see LICENSES/). Compiled by the first Codemagic step.
- Not done: the renderer core (MetalEncoder/MetalPipeline/JNI bridge) that the shaders need, and the JVM launcher.
- Unverified: nothing here was compiled (no Xcode in the authoring environment). First Codemagic run will show shader errors, if any.
