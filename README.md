<img width="1600" height="480" alt="figdraw-banner" src="https://github.com/user-attachments/assets/6f6931e1-205b-47ec-b392-bc20850ae146" />

`figdraw` is a *pure* Nim rendering library for building and rendering 2D scene graphs (`Fig` nodes) with a focus on being small and easy to use.

Features:

- GPU Rendering with OpenGL / Metal / Vulkan!
- Rects & shadows default to SDF (signed-distance-field) primitives for crisp, dynamic, and low memory UI primitives
- Lightweight, multiplatform, and high performance by design! (few or no allocations for each frame)
- Thread-safe renderer pipeline. (render tree construction and preparation can be done off the main thread)
- Text rendering and layout using [Pixie](https://github.com/treeform/pixie/), with automatic Harfbuzzy shaping when the native libraries are available
- Image rendering using a texture atlas.
- Supports layering and multiple "roots" per layer - great for menus, overlays, etc.
- SDF/MSDF (Multi-SDF) based glyph rendering.
- Linear gradients with 2 and 3 stop points.
- Fast Gaussian 2-pass node operation for fast background blurs.
- Clipping and layering support.

See [render ownership](docs/render_ownership.md) for the acyclic render-data
contract and ARC/ORC thread-transfer requirements.

## Quick Start

This part works best with a recent Atlas (>= 0.9.6) version:

```sh
# Try the repo:
git clone https://github.com/elcritch/figdraw
cd figdraw
atlas install --feature:windy --feature:sdl2

# Run an example:
nim c -r examples/windy_renderlist.nim
```

```sh
# Use as a dependency (in your own project):
atlas use https://github.com/elcritch/figdraw
```

Alternatively Nimble should work as well:
```sh
nimble install https://github.com/elcritch/figdraw
```

**NOTE**: If you get errors you may need to install a newer version of Nimble or Atlas that support "features".

### Threaded rendering with Siwin

Run the [resize example](examples/siwin_threaded_resize.nim) with Metal on macOS.
Drag a corner to reveal more of the fixed grid. The colored border should follow
the window. Add a worker delay to see how slow frames affect the resize.

```sh
atlas install --features:siwin
nim r examples/siwin_threaded_resize.nim
FRAME_DELAY_MS=25 nim r examples/siwin_threaded_resize.nim --sweep
```

For Vulkan through Homebrew's MoltenVK, install the Vulkan feature too.

```sh
atlas install --features:siwin,vulkan
nim r -d:figdraw.vulkan=on -d:figdraw.moltenvkBrew examples/siwin_threaded_resize.nim --sweep
```

Set `window.rendersResizeSynchronously = true` to coordinate resize frames.
In `onRender`, update the presentation target and call `event.frame.delay()`
before sending the frame and logical size to the render thread. Keep the
window on its own thread. The worker calls
`renderer.renderDelayedFrame(frame, nodes, size)` for both ordinary draws and
resizes. Cancel any job you replace before drawing.

Ordinary draws leave the window thread free. During a synchronized resize,
Siwin waits up to one second for the worker. On macOS, FigDraw returns the
Metal drawable for presentation in AppKit's resize transaction. Vulkan manages
its own presentation. On X11, FigDraw waits for the Vulkan present or the
render fence before Siwin acknowledges the resize. The example counts replies
accepted by Siwin. It cannot measure when pixels reach the display.

### iOS Simulator

On a Mac with Xcode, an installed iOS runtime, and an iPhone simulator,
run these commands from the repository root.

```sh
atlas install --feature:siwin
tools/ios-simulator.sh
```

The script builds [Orbits](examples/ios/orbits.nim) for the host CPU,
signs the Simulator app locally, and launches it on a booted iPhone or
the first available iPhone. Pass a Simulator UDID to choose a device, or
`--build-only` to create `bin/ios-simulator/FigDraw.app` without launching.
Set `DEVELOPER_DIR` to select a different Xcode installation.

Tap the orbits or press Space to pause and resume. Tap the title to edit it,
then press Return to finish. If Simulator uses the Mac keyboard, choose
**I/O → Keyboard → Toggle Software Keyboard** to show the on-screen keys.

On iOS, `figdraw/windowing` re-exports `siwin/platforms/uikit` for
`runUIKitApp`, scene events and keyboard control.
Orbits creates its window, renderer and event handlers in the scene
connection callback, then returns to UIKit. Call `window.configureUiScale()`
before layout and refresh the scale on resize. FigDraw lays out the scene
in points and renders to the Metal layer at the display's pixel density.
iOS defaults to Pixie text with font hinting off.
Use `loadTypeface("system-ui")` for the UIKit Body face and
`preferredBodyFontSize()` for its Dynamic Type size in points. The example
checks the size while running and embeds a fallback font for devices where
the system font file is unavailable. Pass a scene callback to
`runUIKitApp(connect, sceneChanged)` and call `renderer.finishPendingFrames()`
on `UIKitSceneEvent.didEnterBackground` while the display link is paused.

To check the displayed frames, select a device with
`xcrun simctl list devices available` and run the opt-in test.

```sh
FIGDRAW_IOS_SIMULATOR="your-simulator-udid" atlas-run tests ios_simulator
```

### Install / Usage Notes

**IMPORTANT**: to use features like windy, you'll want to add it to requires:

```nim
requires "https://github.com/elcritch/figdraw[windy]"
```

Alternatively, you can just `atlas use windy`.

## Programs Built with FigDraw

- [Neonim](https://github.com/elcritch/neonim) - cross platform GUI backend for Neovim.

## What's It Look Like?

Here's the primary rounded rect primitive with corners, borders, and shadows:

<img width="715" height="652" alt="Screenshot 2026-02-19 at 1 18 45 PM" src="https://github.com/user-attachments/assets/032bf60c-ff75-4165-a153-04d6eccec1cf" />

Here's it running as an overlay on top of a 3D scene:

<img width="1012" height="781" alt="Screenshot 2026-02-20 at 12 56 09 AM" src="https://github.com/user-attachments/assets/73a0eb3d-23f0-471c-bf61-1f35fa0946ed" />


Here's text rendering curtesy of Pixie. Note that Pixie's layout can be used or custom layout, e.g. for monospaced renderers:

<img width="1012" height="740" alt="Screenshot 2026-02-20 at 12 58 46 AM" src="https://github.com/user-attachments/assets/10de11d1-c528-4c25-9afd-38d282ecd800" />


Here's a video example (unfortunately capped at 30fps) of real time shadows, borders, and corners chaning fluidly at 120 FPS:

https://github.com/user-attachments/assets/aca4783c-86c6-4e52-9a16-0a8556ad1300

## Status

This repo is still under development but the core support for SDF is running! 
The iOS backend uses Metal. Desktop backends include Metal, Vulkan, and OpenGL.

Future directions may include adding support for SDF textures for text rendering using Valve's SDF-text mapping technique. Other directions in that area would be supporting vector images rasterized to SDF textures as well. 

The next big item is hopefully setting up some examples of doing WebGL version with Windy.

An experimental native dynamic-library build is available; see
[Experimental Native Dynamic Library](#experimental-native-dynamic-library).

## Requirements

- Nim `>= 2.0.10` (ARC/ORC-based memory managers; required by `src/figdraw/common/rchannels.nim`)
- A supported renderer. iOS requires Metal. OpenGL builds detect desktop GL
  and GLES contexts at runtime, and Emscripten uses the GLES shader path.

## Using Library

The most stable entry points today are:

- Core types/utilities: `import figdraw/commons`
- Scene graph nodes: `import figdraw/fignodes`
- OpenGL backend: `import figdraw/figrender`

### SVG drawing layers

Import `figdraw/svgs/svg` to load SVGs as ordered paint layers. Ordinary circles,
ellipses, square rectangle fills, lines, and independent Bézier strokes reuse
FigDraw's native drawing primitives. Ellipses use rounded rectangles with separate
X/Y corner radii; their strokes are centered on the SVG path. Opaque connected
strokes use filled geometry. At target widths below two pixels, connected strokes
use cached antialiased coverage images to avoid isolated black pixels. Coverage
resolution follows the target size in power-of-two tiers, capped at 2048 pixels
per texture; cached tiers remain alive with the resource. Translucent stroke
unions at larger widths and complex fills use compact MTSDF images.

The loader supports solid colors (including RGB and inherited `currentColor`),
inline styles, fill rules, transformed paths, stroke caps/joins, miter limits,
dash arrays/offsets, and local `<use>/<symbol>` references. Fractional viewBoxes
are preserved; documents without a viewBox can use explicit pixel dimensions.
Nested object/group opacity retains native vector children and composites each
group once using an offscreen GPU texture. Overlapping children receive the
group opacity once. Basic linear/radial gradients, geometric clip paths, and
alpha/luminance masks use cached RGBA layers, which can nest inside opacity
groups. These cached layers use at least the document's natural resolution,
capped at 4096 pixels on the long edge; `longEdge` can request more detail
within that cap.

Other callers can create `Fig(kind: nkOpacityGroup, opacity: 0.5)` and append
children to it. Metal, OpenGL, and Vulkan reuse offscreen targets by nesting
depth; software backends provide the same compositing semantics. Group targets
cover the frame, and ordinary draws keep their existing shader path.

This remains an SVG subset. Stylesheets/selectors, filters, patterns,
external references, gradient `href` inheritance, non-pad gradient spread,
off-center radial focal points, nested clip/mask references, and explicit mask
regions are unsupported and raise `SvgMtsdfError` where encountered.

```nim
import figdraw/svgs/svg

# Load once and retain while rendering the resulting nodes.
let icon = newSvgMtsdfResourceFromFile("data/Yellow_Star_with_rounded_edges.svg")
var list: RenderList
list.addSvgMtsdf(rect(16, 16, 128, 128), icon)

# Optional: override every source fill and stroke with one tint.
list.addSvgMtsdf(rect(160, 16, 128, 128), icon, fill(rgba(40, 120, 220, 255)))

let scene = newRenders()
scene.setLayer(0.ZLevel, list)
```

Use `newSvgMtsdfResource(svgText)` for an in-memory document. `longEdge`,
`minimumShortEdge`, and `pixelRange` control the base distance-field budget.
Set `renderMode = srmRaster` to cache ordinary fills and strokes as separate,
cropped RGBA images instead of MTSDF fields and native primitives. `longEdge`
sets their document resolution (capped at 4096); scaling reuses the images, so
rebuild the resource for a different raster resolution. Opacity groups remain
isolated, and gradients, masks, and clips retain their existing raster fallback.

Pass `resolveFont` to shape plain, single-line `<text>` using a caller-provided
font. Text supports solid fills, single `x` and `y` baseline coordinates,
`text-anchor`, and `textLength` with `lengthAdjust="spacing"` or
`lengthAdjust="spacingAndGlyphs"`. Text strokes, nested text elements such as
`<tspan>` and `<textPath>`, and text in clipped or masked groups or their effect
definitions are unsupported.

```nim
import figdraw/svgs/svg
from figdraw/common/typefaces import FontRef, fontRef, loadTypeface

let ubuntu = loadTypeface("Ubuntu.ttf")
let label = newSvgMtsdfResource(
  """<svg viewBox="0 0 120 32">
    <text x="60" y="22" font-family="Ubuntu" font-size="16"
      text-anchor="middle" fill="#204060">Hello</text>
  </svg>""",
  resolveFont = proc(family: string, size: float32): FontRef =
    if family == "Ubuntu":
      fontRef(ubuntu, size)
    else:
      nil,
)
```

By default, `adaptive = true` uses a cheap raster probe to estimate each path's
average feature width and increases resolution by 2× or 4× for narrow fills.
Broad fills keep the base resolution. This costs extra loading time and texture
memory only for selected layers; generated fields are retained and reused.
It is a bounded heuristic, not a screen-space error guarantee: small details in
otherwise broad paths may still need a larger `longEdge`. Set `adaptive = false`
to retain the fixed budget. Native geometry and raster-effect layers are unaffected.
Each resource exposes its ordered `layers`, document `size` (`Vec2`), and
`elementCount`. Pass `parent = someFigIdx` to append beneath an existing node.
Targets stretch the document to the supplied rectangle.

Resources retain ordinary `ImageRef` handles; render nodes borrow their IDs.
Keep resources on their creating thread and alive for as long as their nodes
are rendered. Unnamed resources use document contents and field settings as
cache identities. An explicit `name` selects a shared identity, so use distinct
names for different resources. Parse, generation, and file-read failures raise
`SvgMtsdfError`.

Run `nim r examples/svg_layers.nim [input.svg] [output.png] [longEdge] [adaptive|fixed]` to render an SVG
with the GPU backend and save a screenshot of that frame. The demo uses the
bundled Ghostscript tiger by default and writes `svg_layers.png`, reporting load
and scene/capture timings. Metal captures
an offscreen target; OpenGL and Vulkan create a window for rendering and capture.
The imported SVG code is covered by FigDraw's MIT license; its source revision
is recorded in [SVG source history](docs/svg_sources.md).
See the [tiger memory benchmark](docs/svg_memory_benchmark.md) for a comparison
with a whole-SVG Pixie raster.

For an interactive Siwin window, run:

```sh
nim r examples/siwin_svg.nim [input.svg] [--size=N] [--adaptive|--fixed] [--raster|--mtsdf]
```

The viewer opens the tiger by default. Drag with the left mouse button to pan,
scroll to zoom around the pointer, and press `R`, `0`, or Home to fit the SVG.
Use `+`/`-` to zoom around the window center and Escape to close. Resizing keeps
the current view centered; the SVG resource and coverage tiers are reused.
Press `I` to toggle image and MTSDF modes. Press `[` or `]` to change the base
size (48, 96, 192, 384, 768), and `A` to toggle adaptive sizing. The title
shows the active settings. In image mode, the size controls raster resolution
and adaptive sizing has no effect. `--size=N` sets a custom starting base from
32 to 1024; the default is 192 and adaptive.
Adaptive mode still uses that base: narrow paths can receive 2× or 4× the base
scale. Changing either setting rebuilds the resource and may take time, while
preserving pan and zoom. Coverage images for thin strokes use their own
screen-dependent sizing.

### PDF drawing layers

Enable the `pdf` feature with `atlas install --keepFeatures --features:pdf`, then
import `figdraw/pdfs/pdf`. OpenDocs reads PDF documents and page operators.
FigDraw replays paths and embedded images into cropped image layers and draws text
as ordinary FigDraw glyph nodes, in PDF paint order.

```nim
import figdraw/pdfs/pdf

let doc = openPdfDocument("report.pdf")
let page = doc.renderPdfPage(0)
var list: RenderList
list.addPdfPage(rect(16, 16, page.size.x, page.size.y), page)
```

Page indexes start at zero. `newPdfDocument` accepts PDF bytes in memory, and
`pageSize` returns the cropped, rotated size in PDF points. Keep the page resource
alive on its creating thread while drawing its nodes. Reuse it across frames,
and set `longEdge` when you need a different raster resolution.

`renderPdfPage` accepts a `resolveFont` callback that takes the PDF base font name
and requested pixel size and returns a FigDraw `FontRef`. By default, it uses an
embedded TrueType face when available and falls back to `Ubuntu.ttf`.

The initial renderer handles paths, rectangular text clips, Form XObjects, and
grayscale, RGB, stencil, and JPEG images. Unsupported drawing operations, including
shadings, nonrectangular text clips, and stroked or vertical text, raise `PdfError`.

With the `siwin` feature enabled, run `nim r examples/siwin_pdf.nim path/to/file.pdf`.
Use Page Up and Page Down to change pages, drag to pan, scroll to zoom, and press
`R` or Home to fit the page.

### Reusable primitive helpers

The regular `figdraw` import exports `figEllipse`, `figCircle`, `figLine`, and
`figDashedLine`, alongside the existing rounded-border helpers:

```nim
import figdraw

let border = RenderStroke(weight: 3, fill: fill(rgba(40, 120, 220, 255)), cap: scRound)
let oval = figEllipse(rect(20, 20, 120, 60), fill(rgba(240, 245, 255, 255)), border)
let line = figDashedLine(vec2(20, 100), vec2(200, 100), border, [8'f32, 4], dashOffset = 2)
var list: RenderList
list.addRoot(oval)
list.addRoot(line)
```

The ellipse/circle helpers center strokes on the supplied path bounds and prepare
the drawing bounds on the CPU. After changing a node's stroke width or drawable
geometry, call `node.prepareDrawableStroke()` to refresh those bounds. Existing
raw drawable constructors retain their inset-stroke behavior. The CPU selects an
explicit stroke mode and packs its half-width, so fragment shaders evaluate the
band directly without inferring placement from the quad dimensions. Lower-level
`drawableDashedLineOps`, `drawableFilledQuad`, `strokeOutline`, and
`drawableStrokeOutlineOps` expose reusable geometry. Dashed line operations and
stroke-outline meshes can overlap: use a combined outline for translucent cap
or join geometry. The SVG loader selects that union fallback automatically.

### Experimental software rendering with uirelays or Siwin

The software backend renders ordinary FigDraw scenes into Pixie images using
sdfy. It supports elliptical rounded corners, two- and three-stop gradients,
strokes, shadows, nested clips, affine transforms, curves, and MSDF/MTSDF images.
Software and uirelays rendering skip backdrop blur while preserving the panel's
fill, border, and rounded corners. It keeps `typeset`, `placeGlyphs`, glyph IDs, selection
geometry, font fallback, and image/font cache invalidation.

Rounded fills, strokes, shadows, and clip masks rasterize through sdfy's span API.
SSE2/NEON accelerate affine coordinates, circular
or elliptical distances, solid and two-/three-stop/four-corner gradients,
coverage, mask multiplication, and premultiplied blending. Partial batches
and unsupported CPUs use scalar code. `-d:figdraw.sdfySimd=off` forces the scalar
software path for comparison; `-d:sdfyNoSimd` also disables sdfy's SIMD paths.
Window adapters cache bounded shape/glyph images, reusing them across redraws
and integer-position changes. The cache holds up to 64 MiB of image data.
Uirelays composes these individual alpha images through its native driver;
pure software Siwin uses Pixie only for final image composition.
Solid square fills use uirelays' native `fillRect` when their transformed edges
align with driver coordinates. Gradients, rounded shapes, masked or fractional
placements, and effects retain the raster image path. Native fills allocate
no FigDraw image and still appear in explicit screenshots.
Pass `maxCacheBytes` to `newUirelaysContext` or `newUirelaysRenderer` when the
visible images need a larger cache, especially at high display density.
`ImageLayerContext.imageCacheStats()` reports the current frame's hits/misses
and retained bytes/entries.
Oversized images bypass the cache without evicting images they cannot replace.

Explicit native uirelays screenshots compose the current frame's cached images
on demand. They require a cleared frame that fits the image cache; capture
raises `ValueError` if those images have been evicted or the frame exceeds
32,768 image placements. Ordinary drawing continues when capture is unavailable.

Sigils worker pools are internal and automatic. `newSoftwareContext()`,
`newUirelaysContext()`, and `newUirelaysRenderer()` lazily use up to four workers
for large rounded draws. No scheduler setup or shutdown is required. Contexts
with the same worker count share a runtime pool, which stops at process exit.
Use `workers = 1` to force inline rendering, or `workers = 4` to request an
explicit count (the default `workers = 0` selects up to four available CPUs).

Rounded draws covering at least 262,144 framebuffer pixels dispatch disjoint
row tiles to separate Sigils actors. `parallelThreshold` adjusts that cutoff;
small draws stay inline. Every draw waits for all its tiles, preserving layering,
mask nesting, resize safety, and synchronous capture/presentation. Windows,
scene traversal, font caches, and image ownership stay on the calling thread.
Workers receive immutable value parameters and borrowed pixel-buffer pointers,
and worker failures are reported after all submitted tiles finish.

`-d:figdraw.threadedSdfy=off` compiles out worker dispatch while retaining SIMD.
`-d:figdraw.sdfySimd=off` disables sdfy SIMD while retaining worker dispatch.
Both options can be disabled together. Run
`nim r -d:release tests/bench_software_workers.nim` and repeat with
`-d:figdraw.sdfySimd=off` to compare all four configurations.

```sh
atlas install --keepFeatures --feature=figdraw.uirelays

# Capture a scene without opening a window:
nim r examples/software_capture.nim

# Use Siwin's native software window, without uirelays or GPU presentation:
atlas install --keepFeatures --feature=figdraw.siwin --feature=figdraw.harfbuzz
nim r examples/siwin_software.nim

# Use a native uirelays window:
nim r examples/uirelays_renderlist.nim
nim r examples/uirelays_renderlist_100.nim  # same stress options as the siwin launcher

# Use Siwin windows with native uirelays composition:
atlas install --keepFeatures --feature=figdraw.uirelays --feature=figdraw.siwin --feature=figdraw.harfbuzz
nim r examples/siwin_uirelays.nim  # siwin + Harfbuzzy by default
nim r examples/siwin_uirelays_renderlist_100.nim  # 10 copies, only positions animate
# Both renderlist_100 launchers default to fixed sizes, corners, and shadows,
# integer-coordinate movement, and a 128 MiB image cache. They print cache stats.
# -d:figdraw.animateShapes=on animates sizes and shadow parameters.
# -d:figdraw.animateCorners=on animates corners independently.
# -d:figdraw.imageCacheMiB=N changes the cache budget for larger scenes.

# Optional GPU presentation through Windy:
atlas install --keepFeatures --feature=figdraw.uirelays --feature=figdraw.windy
nim r -d:features.uirelays.figDrawWindy examples/uirelays_renderlist.nim

# Keep the siwin / Windy window and event APIs directly:
nim r examples/software_window.nim
nim r -d:figdraw.softwareWindow=windy examples/software_window.nim
```

The static uirelays scene redraws on expose, resize, or density changes and
blocks on window events while idle. The renderlist stress example animates
continuously to measure rendering throughput.

This feature requires released [sdfy 0.8.5](https://github.com/elcritch/sdfy/tree/v0.8.5)
and tracks the elcritch fork's uirelays `feat/rgba-alpha` branch for
full-resolution image presentation and preservation of Cocoa content during
live resizing.

For an offscreen renderer, pass `newSoftwareContext()` to `newFigRenderer`.
`takeOneFrameScreenshot()` returns an independent Pixie image. A custom
`FramePresenter` callback can deliver finished images to an application-owned
window or another image consumer.

For an existing Siwin software window, import `figdraw/software/siwin` and call
`newSiwinSoftwareRenderer(window)` or `newSiwinSoftwareContext(window)`. Create
the window with Siwin's `newSoftwareRenderingWindow`. Inside `onRender`, call
`configureSiwinSoftwareScale(window)` before layout and pass its logical frame
size to `renderFrame`. The presenter reacquires the native buffer each frame,
copies at backing resolution without resampling, and converts RGBA/BGRA formats.
Pixie composites over the background for opaque windows; transparent buffers
retain premultiplied alpha. The adapter uses the same automatic worker pool and
sdfy SIMD paths as uirelays. It creates no GPU context or texture upload and does
not require the uirelays feature. See `examples/siwin_software.nim` for events and
shutdown, including releasing event closures before closing the window.

Applications using siwin or Windy directly can keep an existing window renderer
as a dedicated image presenter. Import `figdraw/software/windowing`, then call
`presentSoftwareFrame(windowRenderer, image)` from the CPU context's presenter
callback. Keep the usual window `beginFrame()` and `endFrame()` around the
software renderer's `renderFrame()` call. The helper uploads/replaces one image
and submits the window backend frame; it does not own the window or events.

For uirelays, initialize its driver and create its window, then use
`newUirelaysRenderer()`. `renderFrame` submits cached individual images; call
uirelays `refresh()` after drawing. Native uirelays and its Siwin driver use
Core Graphics, GDI, or Xft/XRender for composition. Siwin provides only the
window and event loop. The application owns events, refresh, and shutdown, all on the
window thread. Before building or updating scene layouts, call
`configureUirelaysScale(layout)` and use its returned scene size for
`renderFrame`. It combines display density with UI enlargement so glyphs and
shapes rasterize at backing resolution. A 560×360-point Retina window receives
images at two backing pixels per point, while native overlays keep their normal logical coordinates.
Repeat this after a resize or monitor change. The examples retain their fonts
and scene until their size or scale changes, avoiding per-frame font lookup.

System font families resolve through `loadTypeface`, with the normal FigDraw
glyph rasterizer preserving shaped layouts. Native font-engine text is also
available through uirelays `openFont` / `drawText` after the software frame;
the window example demonstrates both paths. Native text overlays follow
uirelays' layout and clipping, rather than the scene's glyph selection or
transform geometry: the relay API does not expose shaped glyph IDs.

Perspective transforms and LCD/subpixel glyph rendering are not supported by
the software renderer. Elliptical fields use the same approximation as the GPU
shaders. Uirelays image composition requires premultiplied-alpha support.
Drivers without it report an error. The native Unix Siwin route uses
X11, including XWayland on Wayland sessions. Explicit legacy FigDraw GPU drivers
remain available for Windy or `-d:features.uirelays.figDrawSiwinGpu`.

### OpenGL windows and atlas updates

Create the native window before its renderer, then call `setupBackend(window)`.
Siwin and Windy renderers select their own OpenGL context when preparing images,
rebuilding the atlas, rendering, or taking screenshots. Resource preparation can
therefore run before `beginFrame()` even after another window or popup rendered.
Direct `OpenGlContext` calls still require the caller to make its native context
current on the owning thread.

Atlas growth preserves existing entries. In-place updates must keep the original
image dimensions and are ordered after previously batched draws. The shared atlas
uses base-level filtering with padded edges to avoid mipmaps mixing unrelated
entries; `Flippy` uploads use their base image, as in the other GPU backends.
Standalone `Texture` objects can still use mipmaps.

Run the OpenGL atlas and context regressions with Atlas:

```sh
FIGDRAW_REQUIRE_GRAPHICS=1 atlas-run tests opengl_atlas -- -d:figdraw.opengl=on
```

Use an X11 or Wayland session on Linux (`xvfb-run -a` provides X11 in CI).
The graphics requirement makes setup failures fail the tests instead of skipping.

### Vulkan diagnostics

The Vulkan backend uses vk14's bindings and requires a 64-bit target and Nim
2.2.4 or newer. It can still use Vulkan 1.0 drivers when the required device and
surface extensions are available.

Build with `-d:figdraw.vulkan=on -d:figdraw.opengl=off` to exercise Vulkan
without the OpenGL backend. Add `-d:figdraw.vulkanValidation` to enable the
Khronos validation layer, including synchronization checks. This diagnostic
build requires `VK_LAYER_KHRONOS_validation` and `VK_EXT_debug_utils` and logs
validation messages; `VulkanContext.validationErrorCount()` reports errors.

With Atlas dependencies installed, run the atlas and popup regressions on Linux:

```sh
FIGDRAW_REQUIRE_GRAPHICS=1 atlas-run tests vulkan_frame_resources siwin_vulkan_atlas -- \
  -d:figdraw.vulkan=on -d:figdraw.opengl=off -d:figdraw.vulkanValidation
```

Run under an X11 or Wayland session (or `xvfb-run -a` for X11 in CI).
`FIGDRAW_REQUIRE_GRAPHICS=1` makes unavailable graphics fail these tests instead
of skipping them. Linux CI runs both display paths with validation enabled.

### Headless shared frames

`newSharedFrameRenderer()` renders without a window using the configured
graphics backend. On Linux and FreeBSD, OpenGL and Vulkan export frames through
DMA-BUF. A `SharedFrame` holds the buffer while a consumer uses it. Its
`SharedFrameDescriptor` identifies the transport in `kind`. For `sfDmabuf`, the
`dmabuf` field holds the FD, dimensions, DRM FourCC, modifier, stride, and
offset for a top-down, single-plane, premultiplied RGBA image.

- For OpenGL, build with `-d:figdraw.opengl=on`. The renderer creates a
  surfaceless EGL OpenGL 3.3 context and uses `EGL_MESA_image_dma_buf_export`.
  The descriptor reports the driver-selected layout, which the consumer must
  support. OpenGL uses one GPU blit to orient the exported image.
- For Vulkan, enable the Atlas `vulkan` feature and build with
  `-d:figdraw.vulkan=on -d:figdraw.opengl=off`. The Vulkan device must support
  exporting linear `DRM_FORMAT_ABGR8888`.

```nim
import figdraw

proc renderExample() =
  let renderer = newSharedFrameRenderer()
  defer:
    renderer.closeSharedFrameRenderer()

  var nodes = newRenders()
  discard nodes.addRoot(
    0.ZLevel, Fig(kind: nkRectangle, screenBox: rect(0, 0, 200, 80), fill: rgba(26, 160, 94, 255))
  )
  renderer.renderFrame(nodes, vec2(640, 480))
  let frame = renderer.takeSharedFrame()
  let descriptor = frame.sharedDescriptor()
  case descriptor.kind
  of sfDmabuf:
    let info = descriptor.dmabuf
    # Send info.fd via SCM_RIGHTS and send the remaining fields as metadata.
    # Keep frame alive until the consumer has finished with the buffer.
```

`takeSharedFrame()` waits for rendering to finish and takes the lease for the
latest submitted frame. The descriptor borrows its native handle from the
lease. Call `frame.close()` on the render thread after the consumer finishes
with the buffer, or drop the last reference on that thread. With both buffers
at the current size leased, rendering raises `SharedFrameBusyError`. A resize
allocates fresh buffers. Outstanding leases remain valid across resize and
after `closeSharedFrameRenderer()`.

The backend modules also expose `newOpenGlDmabufContext()` and
`newDmabufContext()` for direct OpenGL and Vulkan use, respectively. Their
`takeDmabufFrame()` and `descriptor()` calls expose the same DMA-BUF lease.

The [GTK4 example](examples/dmabuf_gtk.nim) starts a separate renderer process,
passes the frame over a Unix socket, and imports it as a GTK texture. It
requires GTK 4.14 or newer built with DMA-BUF support and a display that
supports the exported format.

```sh
nim r -d:figdraw.opengl=on examples/dmabuf_gtk.nim
nim r -d:figdraw.vulkan=on -d:figdraw.opengl=off examples/dmabuf_gtk.nim
```

### Software OpenGL

Set `FIGDRAW_SOFTWARE_GL=1` before starting an application to request Mesa
LLVMpipe instead of GPU acceleration:

```sh
FIGDRAW_SOFTWARE_GL=1 ./figdraw-app
```

On Linux and BSD, FigDraw sets `LIBGL_ALWAYS_SOFTWARE=true` and selects
`GALLIUM_DRIVER=llvmpipe` unless a Gallium driver was already selected. When a
Metal or Vulkan build includes the OpenGL fallback, this setting also selects
the OpenGL backend. The active OpenGL vendor, renderer, version, and detected
software status are logged after context creation.

On Windows, deploy Mesa's `opengl32.dll` and `libgallium_wgl.dll` with the
application. `FIGDRAW_SOFTWARE_GL=1` selects LLVMpipe within that Mesa
distribution, but it cannot replace the system OpenGL library by itself.

Set the variable before process startup when possible. If an application sets
it during startup, call `configureSoftwareOpenGl()` before creating any window
or OpenGL context:

```nim
import std/os
import figdraw/utils/glutils

putEnv("FIGDRAW_SOFTWARE_GL", "1")
configureSoftwareOpenGl()
```

This mode still uses the normal window-system context. A machine without X11
or Wayland also needs a virtual display such as Xvfb; EGL headless contexts are
not currently provided by FigDraw. Native software OpenGL selection is not
currently supported on macOS.

Render list example (build a small scene tree):

```nim
import figdraw/commons
import figdraw/fignodes
import chroma

proc makeRenders(w, h: float32): Renders =
  result = Renders(layers: initOrderedTable[ZLevel, RenderList]())

  let rootIdx = result.addRoot(0.ZLevel, Fig(
    kind: nkRectangle,
    screenBox: rect(0, 0, w, h),
    fill: rgba(255, 255, 255, 255),
  ))

  discard result.addChild(0.ZLevel, rootIdx, Fig(
    kind: nkRectangle,
    screenBox: rect(80, 60, 240, 140),
    fill: rgba(220, 40, 40, 255),
    corners: [12.0'f32, 12.0, 12.0, 12.0],
    stroke: RenderStroke(weight: 3.0, fill: rgba(0, 0, 0, 255)),
  ))
```

Corners are circular by default, so existing `corners` values keep their original
meaning. Set `NfEllipticalCorners` to make `corners` supply each horizontal radius and
`cornerRadiiY` supply the corresponding vertical radius:

```nim
discard result.addChild(0.ZLevel, rootIdx, Fig(
  kind: nkRectangle,
  screenBox: rect(360, 60, 240, 140),
  fill: rgba(40, 120, 220, 255),
  flags: {NfEllipticalCorners},
  corners: [80'u16, 40'u16, 24'u16, 60'u16],
  cornerRadiiY: [28'u16, 64'u16, 12'u16, 36'u16],
))
```

Set all four X radii to half the width and all four Y radii to half the height to draw a
filled ellipse with an `nkRectangle`. The common fields and flag also apply to rounded
masks, clipping, and backdrop blurs. If every X/Y pair is equal, the renderer uses its
existing circular-corner shader path.

Feed the resulting `Renders` into the OpenGL backend; see the examples below for a full render loop.

For a complete working example (window + GL context + render loop), see:

- `examples/windy_renderlist.nim`
- `examples/sdl2_renderlist.nim`

### Image Cache Management

Image IDs are the stable, thread-safe handles for image nodes. `ImageRef` is the
convenience owner you keep in app state when you want FigDraw to retain an image
while it is visible or preloaded.

#### Automatic Management with `ImageRef`

```nim
type GalleryItem = object
  image: ImageRef
  frame: Rect

var visible: seq[GalleryItem]

proc show(path: string, frame: Rect) =
  visible.add GalleryItem(image: loadImageRef(path), frame: frame)

proc imageNode(item: GalleryItem): Fig =
  Fig(
    kind: nkImage,
    screenBox: item.frame,
    image: imageStyle(item.image),
  )

proc hide(index: int) =
  visible.delete(index) # drops the ImageRef; final release queues eviction
```

For scrolling folders or galleries, keep a visible set plus a small preload
margin. Hold `ImageRef`s in the app's gallery/cache state for visible and
preloaded images. UI nodes still use raw `ImageId`s from `imageRef.id`, so render
data stays cheap, copyable, and thread-safe.

Do not create a short-lived `ImageRef` only to copy its ID into a longer-lived
node:

```nim
block:
  let image = loadImageRef("photos/frame-001.png")
  node.image = imageStyle(image)

# `image` has expired here. The node still has an ImageId, but the final
# ImageRef release may queue the image for eviction before the node is rendered.
```

Keep the `ImageRef` alive for at least as long as any visible/preloaded node may
use its ID.

A `Table[ImageId, ImageRef]` or `Table[string, ImageRef]` is also fine when the
key helps reconcile scroll state; the important part is that the value being held
is the `ImageRef`.

#### Manual Management with `ImageId`

You can still work directly with raw IDs and manual clears when you want explicit
control:

```nim
let id = loadImage("photos/frame-001.png")

# Update a video frame or live canvas. Matching dimensions reuse the atlas slot;
# changed dimensions allocate a new slot under the same stable ID.
replaceImage(id, nextFrame)

# Later, when the image scrolls out of the active range:
clearImage(id)

# Or clear several IDs at once:
clearImages([id])
```

`clearImage(id)` and `clearImage(imageRef)` make that image reloadable and remove
its renderer atlas lookup entry. They do not compact or reclaim holes inside the
packed texture atlas. Use `clearImageCache()` or `clearImageCache(renderer)` as
the memory relief path when the atlas grows past a budget; this resets the atlas
storage and currently visible images should be loaded again by the application.

`replaceImage(id, pixels)` publishes the newest pixels to every renderer and
updates FigDraw's replay cache. Existing slots are updated in place when their
dimensions match. If dimensions change, FigDraw removes the old lookup and packs
a new slot. Rebuilt atlases and renderers added later replay the latest pixels.
See `examples/siwin_replace_image.nim` for a real-time Pixie canvas demo.

### Font Cache Management

Typefaces are loaded as `TypefaceId`s. `FontRef` is the convenience owner for a
concrete `FigFont` and its rendered glyph cache. Keep the `FontRef` in app state
while visible or preloaded text may render with that font, and pass `fontRef.font`
to APIs that still need a raw `FigFont`.

#### Automatic Management with `FontRef`

```nim
type LabelItem = object
  font: FontRef
  text: string
  frame: Rect

let uiTypeface = loadTypeface("data/Ubuntu.ttf")
var labels: seq[LabelItem]

proc showLabel(text: string, frame: Rect) =
  labels.add LabelItem(
    font: fontRef(uiTypeface, 18.0'f32),
    text: text,
    frame: frame,
  )

proc textNode(item: LabelItem): Fig =
  Fig(
    kind: nkText,
    screenBox: item.frame,
    textLayout: typeset(
      item.frame,
      [span(item.font, rgba(20, 20, 20, 255), item.text)],
      minContent = false,
      wrap = true,
    ),
  )

proc hideLabel(index: int) =
  labels.delete(index) # drops the FontRef; final release queues glyph eviction
```

Do not create a short-lived `FontRef` only to copy its `FigFont` into a
longer-lived text node or layout:

```nim
block:
  let font = fontRef(uiTypeface, 18.0'f32)
  label.textLayout = typeset(
    label.screenBox,
    [span(font, rgba(20, 20, 20, 255), "Title")],
    minContent = false,
    wrap = true,
  )

# `font` has expired here. The layout may still reference glyph atlas entries,
# but the final FontRef release may queue those glyphs for eviction.
```

Keep the `FontRef` alive for at least as long as any visible/preloaded text
layout may render with that font.

#### Manual Management with Font IDs

You can still clear glyph caches explicitly when you want direct control:

```nim
let
  uiTypeface = loadTypeface("data/Ubuntu.ttf")
  uiFont = FigFont(typefaceId: uiTypeface, size: 18.0'f32)

let layout = typeset(
  rect(0, 0, 320, 48),
  [span(uiFont, rgba(20, 20, 20, 255), "Cached glyphs")],
  minContent = false,
  wrap = true,
)

# Clear glyphs for this exact FigFont:
let fontId = uiFont.convertFont()[0]
clearFontGlyphs(fontId)

# Or force-clear through a FontRef you already hold:
let uiFontRef = fontRef(uiFont)
clearFontGlyphs(uiFontRef)

# Or clear all glyphs rendered from the typeface:
clearTypefaceGlyphs(uiTypeface)
```

`clearFontGlyphs(fontId)` removes cached glyph atlas entries for one concrete
font. `clearFontGlyphs(fontRef)` works when you already hold a managed font. If
you import `figdraw/common/typefaces` directly, `clearFontGlyphs(font)` is also
available for a `FigFont`. `clearTypefaceGlyphs(typefaceId)` removes glyphs for
all sizes and styles using that typeface. `clearImageCache()` resets the shared
atlas storage, so glyphs and images should be regenerated or reloaded by the
application after a full reset.

### Managed Ref Threading

`ImageRef` and `FontRef` are thread-affine convenience wrappers. Pass raw
`ImageId`, `FontId`, `TypefaceId`, or `FigFont` values between threads, then
create a new ref on the target thread if that thread needs ownership. Moving or
sharing `ImageRef`/`FontRef` values across threads is unsupported in this
additive layer. A final ref release queues an eviction hint; the render thread
clears only after all owner tokens for that ID are gone. Manual clear APIs remain
force-clear requests.

### Atlas Usage Queries

Use `atlasUsageSnapshot()` for cheap cross-thread monitoring. It returns the last
usage value published by the render thread, so it may be one or more frames stale
but does not walk backend tables or block on the renderer:

```nim
type
  GallerySlot = object
    path: string
    frame: Rect

  GalleryItem = object
    image: ImageRef
    frame: Rect

var visible: seq[GalleryItem]

proc loadVisible(slots: openArray[GallerySlot]) =
  visible.setLen(0)
  for slot in slots:
    visible.add GalleryItem(
      image: loadImageRef(slot.path),
      frame: slot.frame,
    )

proc resetAtlasIfNeeded[BackendState](
    renderer: FigRenderer[BackendState],
    slots: openArray[GallerySlot],
) =
  let usage = atlasUsageSnapshot()
  if usage.snapshotId > 0 and usage.packedRatio() > 0.85'f32:
    visible.setLen(0)          # release old ImageRefs before the full reset
    clearImageCache(renderer)
    loadVisible(slots)         # reload the currently visible/preloaded images
```

For exact render-thread inspection, query the renderer directly:

```nim
let usage = renderer.atlasUsage()
echo "atlas: ", usage.atlasSize, "px"
echo "live entries: ", usage.entryCount
echo "packer full: ", usage.packedRatio()
```

`usedArea` is the sum of live image, glyph, and generated entries. `packedArea`
is the atlas packer's high-water estimate, including margins and holes left by
cleared entries. For streaming folders, prefer `packedRatio()` when deciding
when to call `clearImageCache(renderer)` and rebuild the visible/preloaded set.

### RenderList Tree Helpers

`addRoot` and `addChild` append nodes to the end of a layer. Use the insert helpers when draw order
or child order matters:

- `insertRoot(root, rootPos)`: inserts a root at `rootPos` in `rootIds`.
- `insertChild(parentIdx, child, childPos)`: inserts a child at `childPos` within a parent.
- `addChildren(parentIdx, children)`: appends roots from another `RenderList` as children.
- `insertChildren(parentIdx, children, childPos)`: inserts roots from another `RenderList` as children
  at `childPos`.

Each helper updates parent indexes, root indexes, and `childCount` after insertion. Batch helpers
preserve internal parent-child relationships from the incoming `RenderList`; incoming roots become
children of `parentIdx`.

Cost note: `addRoot` and `addChild` are amortized O(1) appends. The insert helpers are O(n) in the
target `RenderList` because they may shift nodes, rewrite parent/root indexes, and recompute child
counts. Batch helpers are O(n + m), where `m` is the inserted `RenderList` size, because inserted
nodes are also copied and remapped.

The `Renders` overloads take a `ZLevel` and force inserted nodes to that layer's zlevel:

```nim
var renders = Renders(layers: initOrderedTable[ZLevel, RenderList]())

let root = renders.addRoot(0.ZLevel, Fig(
  kind: nkRectangle,
  screenBox: rect(0, 0, 300, 200),
  fill: rgba(245, 245, 245, 255),
))

discard renders.insertChild(0.ZLevel, root, Fig(
  kind: nkRectangle,
  screenBox: rect(20, 20, 80, 60),
  fill: rgba(43, 159, 234, 255),
), 0)

var menuItems = RenderList()
discard menuItems.addRoot(Fig(
  kind: nkRectangle,
  screenBox: rect(24, 90, 120, 32),
  fill: rgba(40, 40, 40, 255),
))

discard renders.addChildren(0.ZLevel, root, menuItems)
```

### Fragment-backed render trees

`RenderFragments` adds independently replaceable subtrees without changing the rendering behavior
of `Renders` and `RenderList`. A fragment is a persistent logical child or layer-root slot whose
contents can have zero, one, or many roots. Fragment insertion does not copy nodes into the base
`Renders`, so existing base indexes stay stable:

```nim
var fragments = newRenderFragments()
let root = fragments.addRoot(0.ZLevel, Fig(kind: nkRectangle))

var menu = RenderList()
discard menu.addRoot(Fig(kind: nkRectangle))
let menuFragment = fragments.attachChildFragment(0.ZLevel, root, 0, menu)
let menuRoots = fragments.fragmentRoots(menuFragment)

var submenu = RenderList()
discard submenu.addRoot(Fig(kind: nkRectangle))
discard fragments.attachChildFragment(menuRoots[0], 0, submenu)
```

Keep the returned handle to replace that fragment later. `replaceFragment` preserves the fragment's
position and returns its next generation. The handle remains available when the replacement is
empty, so the same slot can become nonempty again:

```nim
var updatedMenu = RenderList()
discard updatedMenu.addRoot(Fig(kind: nkRectangle))
let updatedMenuFragment = fragments.replaceFragment(menuFragment, updatedMenu)
let updatedRoots = fragments.fragmentRoots(updatedMenuFragment)
```

`replaceFragment` is the safe leaf operation: it rejects a fragment that still owns nested
fragment attachments. Replace the narrower child fragment when preserving its identity matters.
Use the explicitly destructive `replaceFragmentSubtree` only when every nested attachment should
be detached and its handles invalidated.

Fragments can be moved or reordered without rebuilding their contents. `moveFragment` places a
fragment beneath a node, while `moveFragmentToRoot` places it in a layer root sequence. Positions
refer to the final logical slot sequence and count both physical nodes and fragment slots. These
operations preserve fragment IDs, generations, cursors, and nested attachments.
For a complete sibling-list reconciliation, use `reorderChildFragments` or
`reorderRootFragments` instead of issuing one move per sibling. The bulk operations run in one
linear pass and keep physical node positions fixed while fragment slots exchange order.

Fragment handles and cursors are bound to their owning tree and generation. Operations reject
foreign, stale, and detached values with `RenderFragmentError`; `handleStatus` can classify a handle
without mutating the tree. Use `updateNode` for controlled visual changes to an existing node.
Layer indexing and `pairs` return detached diagnostic copies rather than mutable tree storage.

`attachRootFragment` adds the same persistent slot behavior to a layer root sequence. `materialize`
creates an independent monolithic `Renders` copy in logical traversal order for compatibility,
diagnostics, or transfer to another thread.

`renderRoot` and `renderFrame` accept the `RenderInput` union (`Renders | RenderFragments`), so
existing whole-tree rendering remains source compatible while a fragment-backed tree can be sent
through the same renderer entry points. The older `insertChildren` and `updateFragment` cursor APIs
remain as compatibility wrappers, but new code should retain a `RenderFragmentHandle`.

The animated examples replace the card fragment every frame while leaving the base render tree
intact:

```sh
nim r examples/siwin_renderfragments.nim
nim r examples/windy_renderfragments.nim
```

## Drawable operations

`nkDrawable` nodes support lines, circles, ellipses, rectangles, Bézier curves, and circular arcs.
Ellipse centers and radii use coordinates local to the drawable node:

```nim
let ellipse = Fig(
  kind: nkDrawable,
  screenBox: rect(20, 20, 160, 100),
  fill: rgba(43, 159, 234, 255),
  drawStroke: RenderStroke(weight: 2, fill: rgba(20, 40, 60, 255)),
  drawOps: @[
    drawableEllipse(vec2(80, 50), vec2(70, 35)),
  ],
)
```

## Transform Nodes

Use `nkTransform` as a non-drawing container to apply transforms to descendants.

- `transform.translation`: simple UI-space translation for all children
- `transform.matrix` + `transform.useMatrix = true`: optional extra matrix applied after translation

Example:

```nim
let tx = result.addChild(0.ZLevel, rootIdx, Fig(
  kind: nkTransform,
  transform: TransformStyle(
    translation: vec2(20.0'f32, 10.0'f32),
    matrix: scale(vec3(1.2'f32, 1.2'f32, 1.0'f32)),
    useMatrix: true,
  ),
))

discard result.addChild(0.ZLevel, tx, Fig(
  kind: nkRectangle,
  screenBox: rect(80, 60, 120, 80),
  fill: rgba(220, 40, 40, 255),
))
```

## Gradients (Fill API)

FigDraw uses `Fill` everywhere a color-style value is needed:

- `Fig.fill`
- `RenderStroke.fill`
- `RenderShadow.fill`
- text span styles (`fs` / `span`)

API:

- Solid fill: `fill(rgba(...))`
- Linear 2-stop: `linear(start, stop, axis = fgaX|fgaY|fgaDiagTLBR|fgaDiagBLTR)`
- Linear 3-stop: `linear(start, mid, stop, axis = ..., midPos = 128'u8)`

`midPos` is `0..255` and controls where the middle stop lands along the gradient axis.
`ColorRGBA` values (like `rgba(...)`) are accepted directly where `Fill` is expected.

Example (box + stroke + text span gradient):

```nim
import figdraw/commons
import figdraw/fignodes
import chroma

proc makeGradientDemo(w, h: float32, uiFont: FigFont): Renders =
  result = Renders(layers: initOrderedTable[ZLevel, RenderList]())

  let panelFill = linear(
    rgba(255, 236, 168, 255),
    rgba(255, 178, 116, 255),
    axis = fgaY,
  )
  let strokeFill = linear(
    rgba(255, 120, 66, 255),
    rgba(72, 197, 255, 255),
    axis = fgaDiagTLBR,
  )
  let titleFill = linear(
    rgba(255, 120, 66, 255),
    rgba(252, 220, 128, 255),
    rgba(72, 197, 255, 255),
    axis = fgaX,
    midPos = 96'u8,
  )

  let root = result.addRoot(0.ZLevel, Fig(
    kind: nkRectangle,
    screenBox: rect(0, 0, w, h),
    fill: rgba(245, 245, 245, 255),
  ))

  discard result.addChild(0.ZLevel, root, Fig(
    kind: nkRectangle,
    screenBox: rect(40, 40, 360, 180),
    fill: panelFill,
    corners: [14.0'f32, 14.0, 14.0, 14.0],
    stroke: RenderStroke(weight: 3.0, fill: strokeFill),
  ))

  let titleLayout = typeset(
    rect(0, 0, 320, 50),
    [
      span(uiFont, rgba(20, 20, 20, 255), "FigDraw "),
      span(uiFont, titleFill, "OpenGL"),
    ],
    wrap = false,
  )

  discard result.addChild(0.ZLevel, root, Fig(
    kind: nkText,
    screenBox: rect(60, 70, 320, 50),
    textLayout: titleLayout,
    # For nkText: glyph colors come from span fills. `fill` is used for selection highlight.
    fill: rgba(255, 235, 170, 255),
  ))
```

## Font Shaping with Harfbuzzy

Standard builds use Harfbuzzy for complex-script shaping, ligatures, font
fallback, OpenType features, and variable-font axes when HarfBuzz 7.0 or newer
and FriBidi are available at runtime. Otherwise FigDraw uses Pixie for layout
and rasterization. The native libraries are not needed to build or run the
Pixie fallback. For example, install `libharfbuzz0b` and `libfribidi0` on
Ubuntu or `harfbuzz` and `fribidi` with Homebrew to enable shaping.

`textBackend()` and `textBackendFeatures()` report the backend selected on the
calling thread. `trySetTextBackend(TextBackendKind.Harfbuzzy)` retries library
discovery and switches that thread when both libraries are available; it returns
false and leaves the current backend unchanged otherwise. Existing layouts keep
their original rasterizer. Call `setTextBackend(TextBackendKind.Pixie)` to select
Pixie explicitly.

Note: Windy is the default example. Harfbuzz support works with Siwin, Surfer or other windowing libraries.

The examples can also explicitly compile the Harfbuzzy text backend:

### windy example
```sh
nim r -d:figdrawTextBackend=harfbuzzy examples/windy_text_shaping_demo.nim
```

### surfer example
```sh
nim r -d:figdrawTextBackend=harfbuzzy examples/surfer_text_shaping_demo.nim
```

For an example or app that should always use Harfbuzzy, put the backend switch
in a sibling `.nims` file:

```nim
# examples/windy_text_shaping_demo.nims
switch("define", "figdrawTextBackend=harfbuzzy")
```

The public text API stays FigDraw-owned: use `typeset` as usual, but pass
shaping controls through `FigFont`.

```nim
import figdraw/commons
import figdraw/common/fonttypes
import chroma

let
  ui = loadTypeface("data/Ubuntu.ttf")
  arabic = loadTypeface("examples/fonts/NotoNaskhArabic-wght.ttf")
  hebrew = loadTypeface("examples/fonts/NotoSansHebrew-wdth-wght.ttf")

  bodyFont = FigFont(
    typefaceId: ui,
    size: 22.0'f32,
    fallbackTypefaceIds: @[arabic, hebrew],
    language: "ar",
    features: @[fontFeature("kern"), fontFeature("liga")],
    variations: @[fontVariation("wght", 560.0'f32)],
  )

let layout = typeset(
  rect(0, 0, 520, 120),
  [span(bodyFont, rgba(30, 34, 40, 255), "Hello שלום السلام")],
  minContent = false,
  wrap = true,
)
```

For text that is already stored as one UTF-8 buffer, `typesetSourceSpans`
accepts styled byte ranges and keeps that source in the returned layout:

```nim
let
  source = initUtf8Runes("Hello שלום")
  styles = [fs(bodyFont, fill(rgba(30, 34, 40, 255)))]
  runs = [StyledTextRun(
    byteStart: 0, byteEnd: source.byteLength.uint32,
    runeStart: 0, runeEnd: source.len.uint32,
    styleId: TextStyleId(0),
  )]
let layout = typesetSourceSpans(
  rect(0, 0, 520, 120),
  source,
  runs,
  styles,
  minContent = false,
  wrap = true,
)
```

Ranges must cover the source in order, match their rune indexes, and refer to
valid entries in the style table.
`typesetSourceSpansForMeasurement` follows the same contract without publishing
glyph images. Harfbuzzy shapes normal-case text with temporary strings for each
shaping group; Pixie currently materializes strings for its span API. Both
backends retain the original `Utf8Runes` as `sourceRunes`. Pixie also shares it
as `runes` when display runes match the source. Case conversion and filtered
controls require separate display runes, with glyph ranges mapped to source.

Paragraph styles add indents, justification (including Knuth–Plass optimal
breaking), hyphenation, and line or paragraph spacing to wrapped text with
either backend:

```nim
let body = fs(
  bodyFont,
  fill(rgba(30, 34, 40, 255)),
  ParagraphStyle(firstLineIndent: 24, align: paJustify, hyphenate: true),
)
```

See [docs/paragraph_layout.md](docs/paragraph_layout.md) for the fields,
hyphenation pattern loading, and benchmarks.

Typeface metadata is parsed once when a face is registered and is available
through the same API with every text backend:

```nim
let info = getTypefaceInfo(arabic)
echo info.family                 # Noto Naskh Arabic
echo info.variationAxes[0].tag   # wght
echo "arab" in info.layoutScripts
```

`localizedNames` includes the original OpenType name records and their
language tags when available. `layoutScripts` and `layoutLanguages` contain
the OpenType GSUB/GPOS tags used during shaping; they are not locale names.

Useful backend modes:

- Default: discover HarfBuzz and FriBidi at runtime and fall back to Pixie.
- `-d:figdrawTextBackend=pixie`: Pixie layout and raster path.
- `-d:figdrawTextBackend=harfbuzzy`: Harfbuzzy shaping with glyph-id
  rasterization.
- `-d:figdrawTextBackend=hybrid`: Harfbuzzy layout converted through the Pixie
  compatibility raster path, useful for diagnostics.

Enable native HarfBuzz shaping and glyph rasterization with HarfNim bidi analysis:

```sh
atlas install --feature:figdraw.textBackendHarfnimBidi --feature:harfbuzzy.harfnimBidi
```

Mixed-direction paragraphs use the regular FigDraw layout API. The only system
library required for this text shaping configuration is HarfBuzz.
Harfbuzzy supplies the HarfNim bidi adapter.

The experimental `textBackendHarfnim` Atlas feature selects HarfNim shaping,
bidi analysis, and glyph outline rasterization. It needs neither the HarfBuzz
nor the FriBidi system library. It requires HarfNim 0.3.6 or later and
Harfbuzzy 0.8.4 or later.

```sh
atlas install --feature:figdraw.textBackendHarfnim
atlas-run tests tests/tfontutils.nim tests/tparagraphlayout.nim
```

This build covers basic OpenType shaping, font fallback, mixed-direction
paragraphs, and monochrome outlines. Language tags currently select the default
OpenType language system. Ranged features and complex-script shaping can differ
from HarfBuzz.

On Windows, `-d:figdrawTextBackend=uirelays` uses native GDI measurements and
per-rune rasterization with the existing GPU glyph atlas. Enable the `uirelays`
dependency feature, or select `textBackendUirelays` to install it and choose the
backend together. HarfBuzz and FriBidi are not required for this build.
This is an opt-in baseline: contextual shaping, ligatures, bidi layout, color
emoji, and native glyph-run extraction are not yet supported. Font case
conversion and glyph overhang beyond the advance remain limitations.

When shaping is enabled, one visual glyph is not necessarily one source rune.
Use the source-aware helpers for selection, hit testing, and carets:

- `selectionRectsFor(sourceRange)`: merged visual selection bands for source
  rune ranges.
- `glyphSelectionRectsFor(sourceRange)`: raw per-glyph rectangles for
  diagnostics.
- `sourceRuneRangeAt(point)`: source range under a local text-layout point.
- `caretPositionsFor(sourceRune)`: visual caret rectangles for a source
  insertion index, including split positions at bidi boundaries.

Installed named fonts are discovered and matched by the host font service:
DirectWrite on Windows, Core Text on macOS, and Fontconfig on Linux and FreeBSD.
FigDraw validates the selected family, full, or PostScript name so a platform's
closest-font substitution cannot satisfy an unrelated request. If a native
provider is unavailable at runtime, installed-font lookup falls back to scanning
the conventional font directories. Style matching is strict: a missing style
advances to the caller's ordered fallback names, then platform defaults. To
prefer the same family's regular face, list that family explicitly as a fallback.
The `findSystemTypeface` lookup returns an `Option[SystemTypeface]`. Its `file`
contains the local `path` and physical `faceIndex`, while `variations` contains
the canonical variable-axis coordinates needed to distinguish named instances.
Call `fontWithSize` on the matched value to load the physical face and retain
those coordinates. `loadTypeface(SystemTypefaceFile)` remains available when a
caller intentionally needs only a physical `TypefaceId`. Native matches must
resolve to one readable local font file and a concrete collection face.
Synthetic or remote faces and multi-file faces are skipped. Core Text provides
named-instance coordinates on macOS; providers that cannot report them omit
those instances instead of returning a different design.

Use the `systemTypefaces()` iterator to enumerate those installed local faces
without first building a sequence. Each yielded `SystemTypefaceInfo` owns its
provider-selected family, subfamily, full, and PostScript names and identifies
the exact typeface by file, collection face index, and variation coordinates. An optional
`SystemTypefaceQuery` applies exact, case- and separator-insensitive `family`
and `subfamily` filters; empty fields are wildcards, populated fields are ANDed,
and a family query returns every style without closest-font substitution.
Enumeration order is platform-native and unspecified, and each `(path,
faceIndex, variations)` identity is emitted at most once.

The OpenType metadata reader remains the portable source of metadata for loaded,
embedded, in-memory, and caller-supplied font files. The
`findSystemTypeface(names, fontFiles)` overload uses it for deterministic
matching within an explicit file list; `refreshSystemFontMetadata()` clears that
scan cache. The existing `findSystemFontFile(names, fontFiles)` overload retains
filename-only matching.
Explicit `.ttc` and `.otc` paths retain their
documented filename-based selection, with face zero as the default only when no
face name matches. FigDraw carries the selected face index through shaping and
rasterization. The current Harfbuzzy raster path renders
monochrome outlines, not color bitmap, SVG, or COLR glyph paint data.

See [docs/font_shaping.md](docs/font_shaping.md) for the data model details and
[examples/windy_text_shaping_demo.nim](examples/windy_text_shaping_demo.nim) for
a complete Arabic, Hebrew, Devanagari, fallback, and ligature demo.

### Constructing glyph arrangements

`GlyphArrangement.textLayout` stores the geometry and source text in a shared
HarfBuzzy layout type. Copies of an arrangement share that storage. Read it
with `arrangement.lines`, `arrangement.positions` and the other field getters,
which never copy. For manually constructed layouts, put geometry and source
fields in `FigTextLayout`:

```nim
var arrangement = initGlyphArrangement(
  textLayout = FigTextLayout(lines: @[0 .. 0], positions: @[vec2(0, 0)])
)
```

Getters are read-only. Change the storage in place with `edit()`, which copies
it first only when another arrangement shares it:

```nim
arrangement.edit().positions[0].x += 2
arrangement.lines = @[0 .. 0] # setters work too
```

Rebuild the generated bindings and native library together when upgrading
across this change.

## Layers and ZLevel

`Renders` is an ordered table of `ZLevel -> RenderList`. Lower zlevels are drawn first, so higher
zlevels appear on top. Each layer can contain multiple roots (useful for overlays, HUDs, menus, etc).

Short example:

```nim
import figdraw/commons
import figdraw/fignodes
import chroma

proc makeRenders(w, h: float32): Renders =
  result = Renders(layers: initOrderedTable[ZLevel, RenderList]())

  discard result.addRoot(0.ZLevel, Fig(
    kind: nkRectangle,
    screenBox: rect(0, 0, w, h),
    fill: rgba(245, 245, 245, 255),
  ))

  discard result.addRoot(10.ZLevel, Fig(
    kind: nkRectangle,
    zlevel: 10.ZLevel,
    screenBox: rect(40, 40, 220, 120),
    fill: rgba(43, 159, 234, 255),
    corners: [10.0'f32, 10.0, 10.0, 10.0],
  ))

  result.layers.sort(proc(x, y: auto): int = cmp(x[0], y[0]))
```

## MSDF Bitmap based SDF Rendering

This has many benefits over regular textures for rendering vector shapes. It acts as a sort of "compression" technique allow us to scale the size of the shape while maintaining sharp edges with small texture sizes. Generally 64x64 can scale up to a fullscreen object with reasonable quality.

The other benefit is being able to draw shadows / strokes / etc similar to regular SDFs! See the blue stroked start below using the same SDF glyph as the others:

<img width="1136" height="780" alt="Screenshot 2026-02-03 at 5 56 30 PM" src="https://github.com/user-attachments/assets/728e7b59-d8db-4408-bc50-637742237022" />


See [examples/windy_msdf_star.nim](examples/windy_msdf_star.nim) for more info.

## Run Tests

Runs all tests + compiles all examples listed in `config.nims`:

```sh
nim test
```

Run a single test:

```sh
nim r tests/trender_rgb_boxes.nim
```

## SDF Rendering (default)

The OpenGL backend renders rounded rectangles and shadows using an SDF shader
path by default:

```sh
nim r examples/windy_renderlist.nim
```

To force the older texture path, compile with `-d:useFigDrawTextures`. Elliptical
fills and strokes use a CPU-rasterized texture in that mode; its legacy shadow cache
still approximates elliptical corners using their horizontal radii.

Notes:

- The main OpenGL shader combines atlas sampling and SDF rendering, switching per-draw via an `sdfMode` attribute (no shader swaps for SDF vs atlas).
- Masks still use a separate mask shader program.
- Current SDF modes include clip/AA fills, annular (outline) modes, and drop/inset shadow modes used by the renderer.

## Fast Rect Masks

Use `NfClipContent` when a node needs normal clipping semantics. It renders a mask and applies it to the node's content, which is flexible but can force the backend to flush queued draws around the mask pass.

Use `NfRectMaskContent` when the mask shape is just the node's rounded rectangle and the content is small leaf-style UI content, such as cells in a list/table, clipped buttons, pills, badges, or compact panels. On Metal this is evaluated as a per-fragment rounded-rect SDF mask, so it can avoid the extra mask pass for the first active rect mask and keep more draw work batched. Other backends fall back to the normal mask behavior, so the flag is safe to use before every backend has a fast implementation.

`NfRectMaskContent` also composes with `NfClipContent`: a scroll viewport can use `NfClipContent`, while each small child item inside it uses
`NfRectMaskContent`.

Example:

```nim
let viewport = result.addRoot(0.ZLevel, Fig(
  kind: nkRectangle,
  screenBox: rect(24, 24, w - 48, h - 48),
  fill: rgba(235, 238, 244, 255),
  corners: [12'u16, 12'u16, 12'u16, 12'u16],
  flags: {NfClipContent},
))

let row = result.addChild(0.ZLevel, viewport, Fig(
  kind: nkRectangle,
  screenBox: rect(32, 40, w - 64, 28),
  fill: rgba(255, 255, 255, 255),
  corners: [6'u16, 6'u16, 6'u16, 6'u16],
  flags: {NfRectMaskContent},
))

# These children can overflow `row`; `NfRectMaskContent` masks them to the
# row's rounded rectangle.
discard result.addChild(0.ZLevel, row, Fig(
  kind: nkRectangle,
  screenBox: rect(20, 44, w - 40, 8),
  fill: rgba(43, 159, 234, 255),
  corners: [3'u16, 3'u16, 3'u16, 3'u16],
))
```

To compare the two paths on your machine:

```sh
nim r examples/windy_clip_mask_benchmark.nim
```

The benchmark renders a table-like scene and compares `clip + sub-clip` against
`clip + rect-mask`.

An inverse mask hides the pixels where its shape overlaps the drawing it masks.
Here a small rounded rectangle crosses the top edge of a card and cuts a gap
in the blue border. The `nkFrame` draws nothing itself. Its box and corners
define the cutout, and its only child is the border. The card fill is a separate
root, so it stays visible through the gap.

```nim
var scene = newRenders()
let card = rect(24, 24, 160, 80)
let cardCorners = [12'u16, 12, 12, 12]

discard scene.addRoot(0.ZLevel, Fig(
  kind: nkRectangle,
  screenBox: card,
  corners: cardCorners,
  fill: rgba(242, 247, 255, 255),
))

let cutout = scene.addRoot(0.ZLevel, Fig(
  kind: nkFrame,
  screenBox: rect(80, 20, 36, 16),
  corners: [8'u16, 8, 8, 8],
  flags: {NfInverseRectMaskContent},
))
discard scene.addChild(0.ZLevel, cutout, figRoundedRectBorder(
  card, cardCorners, fill(rgba(43, 159, 234, 255)), 2,
))
```

Metal, OpenGL, and Vulkan use the fast shader when its mask slot is free.
When an inverse mask is nested inside another fast mask, the GPU composites
the inner drawing as a group through the outer mask. Software renderers combine
mask coverage directly.

Run `nim r examples/siwin_inverse_mask.nim` and move the pointer across the
border to move the cutout.

## Debug Helpers

Import `figdraw/debugtools` for lightweight render-tree inspection helpers. `figVisibility` reports whether a `Fig` is disabled, clipped out, covered by a later opaque rectangle, or visible; `hitsAtPoint` and `topFigAtPoint` inspect clipped bounding-box hits in render order; `colorAt` samples a rendered `Image` or reads one pixel from a backend framebuffer. These helpers are intentionally conservative: clipping and hits use axis-aligned rectangles, and coverage detection handles simple later opaque rectangle covers rather than arbitrary partial overdraw.

## Useful Defines

- `-d:figdraw.names=true`: enables `Fig.name` for debugging (enabled for tests in `tests/config.nims`)
- `-d:useOpenGlEs`: force GLES/emscripten shader sources instead of runtime profile detection
- `-d:useFigDrawTextures`: force the legacy texture-based shape rendering path (disables SDF shapes)
- `-d:openglMajor=3 -d:openglMinor=3`: override the requested OpenGL version (see `src/figdraw/utils/glutils.nim`)

## Text Runtime Flags

Text rendering exposes three runtime toggles:

- `renderer.setTextLcdFiltering(true|false)`
- `renderer.setTextSubpixelPositioning(true|false)`
- `renderer.setTextSubpixelGlyphVariants(true|false)`

Equivalent env vars (read at renderer initialization):

- `FIGDRAW_TEXT_LCD_FILTERING=1` (alias: `FIGDRAW_TEXT_LCD_FILTER`)
- `FIGDRAW_TEXT_SUBPIXEL_POSITIONING=1`
- `FIGDRAW_TEXT_SUBPIXEL_GLYPH_VARIANTS=1`

On OpenGL and Vulkan, enable both subpixel positioning and glyph variants
to select one of ten horizontal offsets per pixel. FigDraw rasterizes and
caches each variant on demand. With either flag off, axis-aligned text
snaps to the nearest device pixel. Fully hinted glyphs skip variants.
LCD filtering works independently. Other backends ignore these flags.

LCD filtering renders text for the subpixels of an LCD panel. FigDraw draws
each glyph's coverage at three times the horizontal resolution, filters it
with FreeType's default five-tap LCD filter, and stores the left, middle and
right subpixel coverage in a glyph image's red, green and blue. The shaders
blend each color channel with its own coverage through dual-source blending.
OpenGL needs the desktop GLSL 3.30 profile; Vulkan needs the device's
`dualSrcBlend` feature. Without them, `renderer.ctx.supportsLcdText()` is false
and text renders in grayscale. `setTextLcdLayout(TextLcdLayout.Bgr)` selects
panels whose subpixels run blue, green, red.

LCD text requires an opaque backdrop. Transparent frames and opacity groups
blend glyphs with their mean coverage. Mask passes also use scalar coverage.
LCD text suits low-resolution displays. On high-density displays grayscale
text is usually as sharp without color fringes.

With the `textBackendHarfnim` feature, glyph images can be hinted for their
pixel size. The default is `TextHinting.None` on iOS and `TextHinting.Light`
elsewhere. `setTextHinting(TextHinting.Light)` fits glyphs
vertically. `setTextHinting(TextHinting.Full)` fits both axes and places
fitted glyphs at whole device pixels. `setTextHinting(TextHinting.None)`
turns hinting off. A font that declines hinting keeps its unhinted outline
and placement. Shaped advances and text layout geometry stay the same.
The setting applies to new layouts on every renderer backend. Existing
layouts keep their hinting and use the glyph images cached for it.

## Experimental Native Dynamic Library

Build the native library and its consumers with Nim 2.4.2, ARC, and
`-d:useMalloc`. FigDraw's build task sets the producer flags, and the project
configuration selects matching flags for `-d:useNativeDynlib` consumers.
Binny reads metadata from this compiler, so use a Nim distribution that
includes the compiler sources and the matching `nifler` and `nifmake` tools.
If the tools are missing, build them from `dist/nimony/src` in the Nim
distribution and place them alongside `nim`. The `sharedlib` feature requires
Binny 0.14.1 or later.

The native library uses HarfNim by default for shaping, bidirectional text,
and glyph rasterization. Atlas installs HarfNim with `sharedlib`. No system
HarfBuzz or FriBidi installation is needed. To choose another backend, pass
the same `-d:figdrawTextBackend=...` to the library build and its consumers.
For example, `nim -d:figdrawTextBackend=runtime build_dynlib` restores runtime
selection between HarfBuzz and Pixie.

Install the dependencies with Atlas, stage the library and bindings in `bin/`,
and run a Siwin example from the project root:

```sh
atlas install --features:siwin,sharedlib
nim build_dynlib
nim c -r -d:useNativeDynlib examples/siwin_renderlist.nim
```

Applications use the same primary import in static and dynamic-library builds:

```nim
import figdraw
```

Windowed applications add the windowing facade:

```nim
import figdraw/windowing
```

With `-d:useNativeDynlib`, `figdraw` selects the generated core facade and
`figdraw/windowing` selects its native windowing facade. Otherwise, `figdraw`
exports the normal renderer and scene API while `figdraw/windowing` exports the
configured Siwin or Windy shim.

The native build task forwards explicit backend defines to the producer, so a
platform-specific library can be selected with the same flags as a static
build, for example `-d:figdraw.vulkan=on -d:figdraw.opengl=off`.

The generated ABI is staged at `bin/figdraw_native_abi.nim`. It exposes Siwin's
`Window`, event handlers, clipboard APIs, and window methods directly; consumers
do not import or compile Siwin. Create a window with `newSiwinWindow`, then call
`newFigSiwinApp(window, atlasSize, pixelScale)` to attach FigDraw rendering. See
`examples/siwin_shared_native.nim` for a client using the generated ABI directly.

`newFigSiwinApp` returns the generated ARC-managed `SiwinRenderer` directly;
there is no separate app handle. Backend queries, text preferences, and frame
operations call FigDraw's renderer routines directly:

```nim
let renderer = newFigSiwinApp(window, 512, 1.0)
let autoScale = configureUiScale(window, "HDI")
renderer.setTextLcdFiltering(true)
echo renderer.backendName()

# For each frame (renders and size are prepared by the client):
refreshUiScale(window, autoScale)
renderer.beginFrame()
renderer.renderFrame(renders, size, true, Color(r: 1, g: 1, b: 1, a: 1))
renderer.endFrame()
```

The constructor retains window attachment and initial UI-scale configuration;
raw clients retain the returned auto-scale policy and refresh it before frames.
Alternatively, create a renderer through the raw `newFigRenderer` export and
attach it with `setupBackend`. Presentation targets are generated native types
with direct creation/update APIs, not facade placeholders.

`SiwinRenderer`, `SiwinRenderBackend`, and `SiwinPresentationTarget` are opaque
generated types: use their native procedures rather than inspecting backend
fields. Metal, Vulkan, and OpenGL implementation types stay in the producer;
clients do not import Cocoa/Metal or compile graphics-backend modules. The same
`native_dynlib.json` selects these types on every platform. Build and distribute
the generated ABI alongside its matching platform/backend library; opacity does
not make one binary ABI portable across operating systems.

The facade retains a small lazy renderer owner so OpenGL setup happens after
window creation. It preserves constructor/frame defaults and refreshes automatic
UI scaling in `beginFrame`, while a converter exposes the same typed renderer
for direct backend, text-preference, presentation, and end-frame calls.
It retains the attached window separately for UI-scale tracking, without reading
the opaque renderer's internal state.

Dedicated rendering is also available through the raw ABI. After `setupBackend`,
check `supportsDedicatedRenderThread()`, obtain and update the
`presentationTarget()` on the window thread, then call
`useDedicatedRenderThread()` before moving frame work to the render thread.
`backendSupportsDedicatedRenderThread()` provides the backend-level capability
query; OpenGL remains window-thread-bound.

The generated ABI reuses `bumpy.Rect`, Pixie's `Image`, Vmath's `Vec2`, `IVec2`,
and `Mat4`, Chroma's `Color`, `ColorRGBA`, and `ColorRGBX`, and stdlib `Rune` and `Slice`
types directly.
It also shares `FontVariation`, `SystemTypefaceFile`, and `SystemTypeface`
metadata, so exact typeface loading and sizing need no boundary copies.
No boundary casts or separate `IntSlice` type are needed. Import shared-library
constructors and accessors where needed (for example, `ivec2`, `x`, and `y` from
Vmath); the producer uses Vmath's default layout, so clients must use the same
layout. `initUtf8Runes` accepts `sink string` or `openArray[Rune]` directly, and
`loadImage` and `replaceImage` accept `sink Image`.

The raw ABI exports Pixie's pixel getter, RGBA setter, and RGBA fill directly.
`image[x, y]` returns premultiplied `ColorRGBX`. The facade keeps straight-alpha
`ColorRGBA` reads by converting that result with Chroma's `rgba()`.

The `figdraw/dynlib` facade retains semantic conversions such as color-to-fill
and rune-sequence-to-UTF-8 storage, plus constructor defaults omitted from the
generated bindings. It uses the same shared types and generated window/event
types. Event closures are ordinary Nim closures; avoid capturing their owning
window (or clear its handlers before releasing it) to prevent ARC reference cycles.

Interactive move/resize and window-menu methods accept `Option[Vec2]` directly;
the facade also converts a plain `Vec2` to `some(position)`. Raw icon methods
accept `PixelBuffer` or `nil`. The facade keeps `window.icon = image` through a
borrowed-pixel conversion; keep the image alive when using `toPixelBuffer`
separately.

The same switch is supported by `siwin_cell_grid.nim`,
`siwin_image_renderlist.nim`, and `siwin_two_windows.nim`.

## Thread Safety Notes

- Rendering is structured so that preparing render lists/trees can be done off-thread.
- GPU resource submission (OpenGL calls) must happen on the GL thread; the backend enforces this separation.

### Optional CBOR scene interchange

See [CBOR scene interchange](docs/cbor.md) for the opt-in versioned protocol, resource resolvers, and supported scene values.

## License

See `LICENSE`.
