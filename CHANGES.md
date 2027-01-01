# Changes

## Unreleased

- Release deferred Metal drawables after synchronized macOS window resizes.

## 0.56.1

- Render full redraws directly into Metal window drawables. Screenshots copy
  pixels on demand, and incremental frames still preserve prior contents.
- Allocate window-sized Vulkan and OpenGL backdrop blur textures on first use
  and release them when the render target changes size.
- Release Metal host views, layers, and drawable surfaces when macOS windows close.

## 0.56.0

- Compact frozen glyph arrangements with shared templates and explicit
  horizontal positions. The renderer reads glyphs by value. For callers that
  need a sequence, use `@(layout.arrangedGlyphs)`. See [retained glyph
  layouts](docs/glyph_layouts.md) for the read and edit APIs and benchmarks.
- Draw cached software images without allocating a sampler per image, and
  skip tint interpolation when all four corners use the same color.
- Require Binny 0.16.0 and Nim 2.4.4 for native library builds. Expose packed
  glyph reads and copy-on-write edits through the native bindings.
- Remove fractional glyph positioning, atlas shifts and rasterized offset
  variants. Axis-aligned glyph images snap to device pixels. Shaped advances,
  hinting and LCD filtering are unchanged.
- The two `FIGDRAW_TEXT_SUBPIXEL_*` environment variables are ignored. The
  static renderer's positioning and glyph variant setters are deprecated and
  do nothing. Their getters and runtime queries return false.
- Remove the backend positioning methods, native positioning exports,
  glyph variant helpers and `subpixelVariant` arguments from glyph hashing
  and rasterization. Rebuild native bindings and callers together.

## 0.55.3

- Shared-library clients can import SVG resource and font handle declarations
  without compiling SVG parsing or font shaping.

## 0.55.2

- Read Windows UI scaling from Siwin and convert Win32 client dimensions and
  mouse coordinates from backing pixels to logical units.
- Use the Siwin fix for native popup positioning on Windows.

## 0.55.1

- Require HarfNim 0.4.0 for the HarfNim text backend. Shaping and glyph
  rasterization reuse parsed typefaces across threads and sizes. Each thread
  keeps its own decoded outlines and hinting caches.
- Update Siwin so Windows programs start without `vulkan-1.dll`. Vulkan is loaded
  only when a Vulkan window is created.

## 0.55.0

- Use Thetos 0.17.3's `Box` for shared glyph layouts and hyphenation patterns. FigDraw
  drops its direct dependency on `threading`. `GlyphArrangement.shared` and
  `shareGlyphArrangement` now use `Box` instead of `ConstPtr`.
- Use Sigils' channel in the Siwin shared-payloads example to fix a GC-safety
  compile error on Nim 2.2.12.

## 0.54.1

- On Metal, wrap a render in `renderer.ctx.withMetalDrawable(drawable)` to
  use a drawable supplied by `CAMetalDisplayLink`. This lets a shared renderer
  serve other windows while a covered window waits for a drawable.

- Fix Metal texture uploads and screenshot readback on Intel Macs. If Metal
  fails on macOS and no OpenGL context is current, FigDraw reports an error
  instead of calling OpenGL without a context.

## 0.54.0

- Use HarfNim by default in the native dynamic library and its Nim facade.
  Building and running the library no longer requires system HarfBuzz or FriBidi.
- Use upstream Siwin's `Frame` for threaded rendering and synchronized resize.
  Use `renderDelayedFrame` for a complete draw, or pass the delayed frame to
  `endFrame` in place of the old `ResizeCompletion`. See
  [the resize example](examples/siwin_threaded_resize.nim).
- Add iOS support through Siwin's UIKit window and Metal layer. iOS uses
  Pixie text by default and starts with font hinting off. Run
  `tools/ios-simulator.sh` to try the touch and keyboard example in Xcode Simulator.
- Resolve the iOS `system-ui` face and Dynamic Type Body size through UIKit.
  Filename lookups use the iOS font directory even in the Simulator.
- Size Pixie glyph images in device pixels, including ink that extends below
  the line height, without applying the display scale twice.
- Finish pending Metal frames when the Orbits scene enters the background.
  Use the MetalX clear-color fix for render targets on Apple platforms.

## 0.53.5

- X11 resize frames can wait for Vulkan presentation before their window manager
  is notified. Drivers without presentation waits use the rendering fence.
- On macOS, a Metal frame's presentation can be deferred to the thread that
  owns the window. After `deferNextPresent`, the next frame keeps its drawable
  until the GPU has finished it. `takeDeferredPresent` returns it, and
  `presentWithTransaction` presents it in that thread's Core Animation
  transaction. A resize handler can then show the new window size and the
  frame rendered for it together, even when that frame was rendered on
  another thread.
- Require Harfbuzzy 0.8.4 or later. The `textBackendHarfnim` feature also
  requires HarfNim 0.3.6 or later. Rendering workers can clean up their
  thread-local text and hinting caches.

## 0.53.4

- LCD filtering now renders real subpixel text in place of the earlier
  grayscale blur. Glyph coverage is drawn at three times the horizontal
  resolution and filtered with FreeType's five-tap LCD filter. The OpenGL
  (desktop GLSL) and Vulkan (`dualSrcBlend`) shaders blend each color channel
  with its own coverage through dual-source blending.
- Add `setTextLcdLayout()` for RGB and BGR subpixel order.
- Add `BackendContext.supportsLcdText()` and `drawGlyphImage()`. Text uses LCD
  rendering when `textLcdFilteringEnabled()` and `supportsLcdText()` are both
  true; otherwise it stays grayscale.
- `applyLcdFilter()` is deprecated.

## 0.53.3

- The `textBackendHarfnim` feature rasterizes glyphs hinted for their pixel
  size using TrueType bytecode or HarfNim's automatic hinter.
  `TextHinting.Light` fits Y and preserves fractional X placement.
  `TextHinting.Full` fits both axes and places fitted glyphs at whole
  device pixels. `TextHinting.None` disables hinting. Text advances and
  existing layouts retain their geometry.
- The `textBackendHarfnim` feature requires HarfNim 0.3.5 or later and
  Harfbuzzy 0.8.3 or later.

## 0.53.2

- Require Harfbuzzy 0.8.1 or later, and upstream HarfNim 0.2.1 or later for
  the `textBackendHarfnim` feature. HarfNim now avoids copying font variation
  data when computing glyph bounds.

## 0.53.1

- Prepare SVG geometry and pixels on a worker, then install image and font
  references on the drawing thread.

## 0.53.0

- Add `newSharedFrameRenderer()` and `takeSharedFrame()` for headless rendering
  and frame export. Vulkan and EGL/OpenGL provide DMA-BUF descriptors on Linux
  and FreeBSD. Shared frame leases track handle ownership and buffer reuse.
  The GTK4 example demonstrates cross-process rendering.

## 0.52.2

- Standard text positioning also snaps glyphs to device pixels, on every
  backend. Text in boxes at fractional positions, such as right-aligned
  labels, drew glyphs between pixels, and bilinear atlas sampling blurred
  them. This was the only positioning on Metal and the software renderer, and
  the default on OpenGL and Vulkan. Glyphs now round to the nearest device
  pixel, so each glyph's spacing moves by at most half a device pixel.
  Rotated or skewed text, and custom backends without `transformPoint`, keep
  their laid-out positions.

## 0.52.1

- The `siwin` feature requires siwin 1500e22e, which parents Wayland popups
  to libdecor-decorated windows. On compositors without server-side
  decorations, such as GNOME/Mutter, popups no longer fail with
  `Wayland popup parent must expose an xdg_surface`.

## 0.52.0

- Subpixel text positioning snaps glyphs to device pixels instead of to the
  text box's local coordinates. Text boxes at fractional positions, such as
  right-aligned labels, used to draw every glyph between pixels and blur it.
  Glyphs now also snap to the nearest device row. Standard positioning is
  unchanged.
- Breaking for custom backends: `BackendContext` gains a `transformPoint`
  method, which maps a point through the current transform. Its default
  raises, so backends that render text with subpixel positioning must
  implement it. The OpenGL, Vulkan, Metal and software contexts do.

## 0.51.0

- Share heavy `Fig` payloads instead of deep-copying them. `GlyphArrangement`
  keeps its glyph, line and span storage in a thetos `Box`, `Utf8Runes` is an
  immutable boxed buffer instead of a `ref`, and `drawOps` is a boxed
  `DrawOps`. Copying a text or drawable `Fig` now costs atomic refcount
  increments, so a plain copy is enough to hand render data to another thread.
  Build arrangements with `initGlyphArrangement(...)` instead of a
  `GlyphArrangement(textLayout: ..., spans: ...)` literal, and use
  `default(Utf8Runes)` instead of `nil`. `DrawOps` keeps the common `seq`
  operations.
  Requires Nim 2.2.12 and thetos 0.15.0.
- Breaking: arrangement field getters (`arrangement.spans`, `.positions`, ...)
  and `drawOps[i]` are read-only, so reading never copies shared storage.
  Change storage in place with `edit()`, which copies it first only when it is
  shared: `arrangement.edit().spans.add span`,
  `node.drawOps.edit()[0].box = box`. Setters such as `arrangement.lines = ...`
  and `drawOps.add`/`[]=` are unchanged.
  A `for` loop directly over a getter (`for span in arrangement.spans`) still
  copies the seq under Nim 2.2, so hot code should index it or pass it to an
  `openArray` parameter. FigDraw's own glyph, line and span lookups do, and
  `Utf8Runes` and `DrawOps` iteration read their storage in place.
- HarfBuzz layout shapes straight into the arrangement's storage, with one
  copy-on-write check per shaped group instead of several per glyph, and
  reserves the glyph arrays from the rune count instead of regrowing them.
- HarfBuzz layout caches glyph extents per font and glyph on each thread
  instead of reading them from the font for every glyph occurrence.
- Read boxed payloads with thetos's non-raising `Box.unsafeGet` after the
  empty check. Under `--exceptions:goto`, a raising read made every caller
  load the thread-local error flag, and text layout runs these readers once
  per glyph. `Utf8Runes.bytes` now returns an empty string for a default
  value instead of raising `ValueError`. Requires thetos 0.15.0.
- Add `examples/siwin_shared_payloads.nim`, a live demo that edits shared text
  and drawable payloads every frame while a worker thread checks the snapshots.
- Traverse `RenderFragments` children without copying edge tables, and move
  nodes instead of copying them in `materialize` and `Renders.setLayer`.
- Find a fragment's attachment through a non-owning parent link, so
  `moveFragment` and `removeFragment` no longer search the whole graph.

- Draw plain SVG text through the normal FigDraw font layout and glyph cache
  when the caller provides a font resolver.

- Report intrinsic text widths and glyph bounds without implicit font-size padding.

- Add `NfInverseRectMaskContent` to cut a rounded rectangle out of a node's
  drawing and descendants.

- Store glyph geometry and source text in HarfBuzzy's shared `TextLayout`.
  Construct custom arrangements with `textLayout: FigTextLayout(...)`.
  Build the native library and its generated bindings together when upgrading.
- Use HarfBuzzy's shared paragraph engine and hyphenation parser for the
  HarfBuzzy and Pixie text backends.

- Add `ParagraphStyle` to `FontStyle` for first-line, hanging, and tail indents,
  per-paragraph alignment, justification, line spacing, and paragraph spacing.
  The HarfBuzzy and Pixie backends share one paragraph layout pass; UIRelays
  ignores paragraph styles.
- Add Knuth–Plass optimal line breaking for justified paragraphs, falling back
  to greedy breaking when no set of breaks fits.
- Show soft hyphens only at line breaks, and add Liang-pattern hyphenation with
  loaders for hyph-utf8, TeX, and LibreOffice `.dic` pattern files and a
  thread-safe per-language registry. FigDraw bundles no language patterns.
- Break bidirectional paragraphs in source order, so right-to-left paragraphs
  fill their first lines and use the first-line measure there.
- Let spaces at a wrap hang past the measure, and ignore them when centering or
  right-aligning wrapped lines.
- Add `ParagraphStyle.overflowWrap`: `owAnywhere` breaks words without a
  shaping-safe boundary at any cluster boundary instead of overflowing.
- Speed up HarfBuzzy layout of long paragraphs about 250×: glyph source mapping
  and cluster lookups were quadratic. Add `tests/bench_text_layout.nim`.

- Add opt-in compact CBOR scene interchange with text and image resource resolvers.

- Add opt-in PDF drawing layers and a Siwin viewer. OpenDocs parses each page,
  and FigDraw renders its text through the shared glyph cache.

- Add an SVG image-rendering mode with separately cached fill and stroke
  layers, and let the Siwin viewer toggle between image and MTSDF modes.

- Let the Siwin SVG viewer change MTSDF base size and toggle adaptive sizing,
  including command-line starting options, while preserving the view.

- Switch the Vulkan renderer to vk14 while keeping context-local dispatch and
  Vulkan 1.0 fallback. The vk14 backend requires a 64-bit target and Nim 2.2.4
  or newer.
- Load Vulkan on demand and report missing libraries and entry points as
  catchable errors.
- Add the opt-in Windows UIRelays text backend. Native font measurements and
  per-rune rasterization feed the existing GPU atlas without HarfBuzz/FriBiDi.
  Font collection faces, custom line spacing, and bounded native-font ownership
  are supported; contextual shaping and native glyph-run layout remain future work.

- Add a reproducible tiger memory benchmark comparing layered SVG rendering
  with a cached Pixie raster, with measured results in the SVG benchmark notes.

- Add a Siwin SVG viewer with drag panning, pointer-centered wheel zoom,
  keyboard zoom, and fit-to-window controls.

- Antialias thin SVG stroke meshes with cached coverage images, retaining
  fractional opacity and reusing resolution tiers across render lists.
- Preserve fractional image and distance-field rectangles on GPU backends so
  SVG fills and strokes stay aligned instead of snapping independently.

## 0.50.2

- Skip Siwin's hidden OpenGL and software surface flushes on macOS while a
  Metal layer presents frames. Resume the OpenGL flush if rendering falls back
  to OpenGL.

## 0.50.1

- Build the native FigDraw library and its bindings with Nim 2.4.2 and
  Binny 0.14.1 or later. Binny can generate C ABI bindings for Nimony clients.
- Add the experimental `textBackendHarfnim` Atlas feature for Nim shaping,
  bidirectional text, and glyph outline rasterization.
- Add the `textBackendHarfnimBidi` Atlas feature for native HarfBuzz shaping
  with HarfNim bidirectional analysis.

## 0.47.1

- Preserve fractional GPU filled-quad vertices so thin SVG stroke meshes no
  longer collapse through whole-pixel rounding on Metal, OpenGL, and Vulkan.
- Adapt SVG distance-field resolution to estimated feature width, with bounded
  2×/4× tiers for narrow paths and `adaptive = false` for a fixed budget.
- Expose field resolution and timing comparisons in the SVG screenshot demo.

## 0.47.0

- Import Merenda's SVG parser and ordered drawing layers through `figdraw/svgs/svg`.
  Reuse native ellipse/circle, rectangle, line/curve and filled-quad primitives;
  retain MTSDF fields for complex fills and translucent stroke unions.
- Preserve RGB colors, inline styles/currentColor, fractional viewBoxes, local
  use/symbol instances, connected joins, dash phase, and isolated group opacity.
  Support basic gradients, geometric clips, and alpha/luminance masks through
  cached compositing layers; normalize parse failures to SvgMtsdfError.
- Add reusable figEllipse, figCircle, figLine, figDashedLine and stroke geometry
  helpers. Center new ellipse/circle helper strokes while preserving existing
  raw drawable behavior, and scale software distance fields like GPU fields.
- Prepare centered stroke bounds in CPU constructors and pack band half-widths
  on the CPU. Select explicit GPU band modes to remove per-fragment placement
  comparisons; refresh edited nodes with prepareDrawableStroke.
- Decode packed GPU ellipse radii without rounding full elliptical corners to
  zero at the float32 precision limit.
- Composite nested SVG opacity groups on the GPU while retaining native child
  geometry. Expose nkOpacityGroup for other callers, pool GPU group targets, and
  preserve inherited clip coverage when overlapping children are composited.
- Render examples/svg_layers through the GPU and save a screenshot of the frame.
- Retain generated images through FigDraw's thread-local ImageRef ownership API.

- Load Vulkan lazily so a missing loader can fall back to OpenGL.

- Select Harfbuzzy automatically when HarfBuzz and FriBidi are available at
  runtime, falling back to Pixie otherwise. Existing layouts retain their
  rasterizer when the selected backend changes.

## 0.46.2

- Require released Harfbuzzy `^= 0.5.1` for the optional HarfBuzz backend,
  replacing the temporary outline API commit pin. This uses the merged upstream
  `harfbuzz-nim` bindings and their static C++ and Windows fixes.
- Use Harfbuzzy's current library override names in Windows and bundled-static
  CI checks.
- Fix fallback script lookup with Harfbuzzy's runtime imports in C++ and Windows
  builds, and check C++ effect compatibility in CI.

## 0.46.1

- Use Harfbuzzy's 0.5.0 glyph outline API and managed font handles, removing
  FigDraw's raw HarfBuzz draw bindings and callbacks. Pin the outline API commit
  while upstream PR #4 is pending. The optional backend now requires Nim
  2.2.10 and Unix `pkg-config` discovery.
- Use the `harfbuzz-nim` static-support PR through Harfbuzzy for Unix C
  bundled-static builds, retaining the Windows/C++ compatibility backend.

## 0.46.0

- Rasterize cached shape/glyph images with sdfy, with native uirelays or final
  Pixie composition for software Siwin. Skip software/uirelays backdrop blur.
- Add the native `uirelays_renderlist_100` launcher with the same options as
  `siwin_uirelays_renderlist_100`, including fixed corners by default.
- Block on Siwin events in the static pure software example instead of
  continuously redrawing an unchanged scene.
- Make native renderlist stress examples move cached images by default; opt in
  to size/shadow animation with `figdraw.animateShapes`. Use a configurable
  128 MiB example cache, report hits/misses, and avoid copying cached pixel
  buffers while choosing an eviction candidate.
- Draw aligned solid square fills through uirelays' native rectangle relay,
  retaining mixed native/image screenshot order. Remove the stress example's
  redundant background image and keep oversized images from flushing its cache
  after maximizing the window.
- Fix software square Bézier caps, clamped MSDF/MTSDF edge sampling, and small
  fractional-scale uirelays frame sizes found during Astra review.
- Redraw the static uirelays example only when invalidated and wait for events
  while idle; keep the renderlist stress scene continuously animated.
- Track uirelays' `feat/rgba-alpha` branch for premultiplied-alpha drawing,
  native blocking Siwin event waits, refresh notification suppression, and
  reusable RGBA upload slots.
- Present directly to Siwin software-window pixel buffers with backing-scale
  layout, resize-safe buffer acquisition, RGBA/BGRA conversion, and Pixie
  composition for opaque windows. Add a Harfbuzzy-default `siwin_software`
  example sharing sdfy SIMD and automatic workers without uirelays or a GPU
  presentation context.
- Use automatic internal Sigils worker pools for large software rounded
  draws and masks, with disjoint row tiles and a barrier after each draw.
  Add `figdraw.threadedSdfy` and `figdraw.sdfySimd` boolean build options;
  software renderers lazily use up to four workers without application setup.
- Use sdfy's borrowed span API for software rounded fills, strokes, shadows,
  and masks. Vectorize gradients, affine coordinates, coverage, mask
  multiplication, and premultiplied blending in addition to distance fields.
- Retain software example scenes and fonts across redraws to avoid repeated
  font discovery, file loading, and logging.
- Render uirelays frames and glyphs at display backing resolution. Preserve
  Cocoa contents during live resize through the pinned uirelays fixes.
- Add `siwin_uirelays.nim`, selecting siwin and Harfbuzzy by default.
- Batch rounded-shape distances using SSE2/NEON in software fills, strokes,
  shadows, nested masks, and backdrop-blur boundaries. Prepare radii once per
  draw and use the circular kernel where possible. Preserve affine sampling,
  scalar tails, gradients, and premultiplied compositing.
- Require released sdfy 0.8.5 for SIMD span rendering.

- Add an experimental sdfy software backend with elliptical corners, gradients,
  shadows, clipping, curves, distance images, and the existing glyph layout API.
- Add optional uirelays presentation through its native, siwin, or Windy driver.
  Use uirelays 0.11.0 and sdfy's elliptical-corner support.

## 0.45.0

- Respect Harfbuzzy's static linking option when importing glyph-drawing
  functions, so glyph rasterization does not load a second HarfBuzz library.
- Require Harfbuzzy 0.3.0 for dynamic and static builds.
- Use concrete query-parameter iterators with Windy to support Nim devel.

## 0.44.0

- Use Siwin's platform ABI fixes and reusable X11 visual/XCB helpers.
  Pin upstream Siwin with merged [#58](https://github.com/levovix0/siwin/pull/58).
- Accept Siwin's `uint64` Vulkan surfaces without losing their upper bits;
  retain pointer inputs for other window backends.
- Mark recursive fragment and diagnostic render trees acyclic; rely on Nim
  inference for other render data. Document the downward ownership contract.
- Add cross-thread ARC/ORC render-data coverage and fragment-cycle rejection
  regressions.
- Borrow the host window in the Siwin renderer and its OpenGL fallback state,
  breaking the window/callback/renderer cycle. Callers keep the window alive
  through rendering and renderer cleanup.
- Add `finishPendingFrames` to wait for submitted Metal, Vulkan, or OpenGL work
  before releasing a presentation target. Renderer types remain cycle-capable.

## 0.42.0

- Add immutable shared glyph arrangements and glyph-range views for line render
  nodes. Frozen arrangements discard redundant position and selection arrays
  when arranged glyphs contain the same geometry.
- Add `typesetSourceSpans` and its measurement variant for compact
  `StyledTextRun` ranges and a separate `FontStyle` table. Layouts retain the
  shared `Utf8Runes` source. Pixie reuses it for display text when unchanged
  and maps converted or filtered glyphs back to original source byte ranges.
  Harfbuzzy shapes normal-case ranges without keeping a string per styled run.
- Expose sparse rune/byte position lookup on `Utf8Runes` so callers can create
  byte ranges without a dense index.
- Preserve the existing Pixie typesetting and arrangement-conversion proc
  signatures, keep fonts and colors aligned when Pixie filters a whole control
  span, and raise `ValueError` when borrowing bytes from a nil `Utf8Runes`.

## 0.41.0

- Allocate Metal backdrop and rect-mask storage on first use, release optional
  textures on resize or after three frames without blur, and avoid duplicate CPU
  index and screenshot buffers.

- Move the ownership-safe fixed-ring RChan implementation and its regression
  suite to Sigils 0.31.0; keep a compatibility import for existing FigDraw
  callers and exercise image-message replacement through the shared channel.

- Store `RChan` messages in a fixed typed ring, transferring isolated values
  with `swap` under the lock. Remove per-message allocations and send rollback;
  preserve `tryTake` sources on failure and receive isolated values directly.
  Initialize vacant slots without constructing payload field defaults.
- Release image-message subscription channels and all ring storage. Run payload
  hooks outside channel locks and reject reentrant operations during teardown.
- Add Linux/macOS RSS regressions covering both `tryRecv` and blocking `recv`.

## 0.40.2

- Export producer-owned `RenderFragments`, fragment handles, cursors, and their
  mutation/query API through the native dynamic-library facade. Render fragment
  trees can now be rendered directly through `figdraw/windowing`.
- Add the `imageStyle(ImageId, Fill)` overload to the native facade and preserve
  custom fills for both image IDs and image references.

## 0.39.0

- Expose `resetFontCache` and font/source/metadata lookups through the regular
  and native `figdraw` imports. Reset font registration and glyph caches together,
  preserving static typeface registrations and ordinary images by default.
- Export font metrics, glyph rasterization and selection helpers, and system-font
  discovery through the native facade. Keep font ownership and image-message
  subscriptions opaque; raise missing-cache lookup errors in the consumer using
  producer-side status-returning lookups.
- Hide native renderer, backend-state, and presentation-target fields behind
  Binny 0.5.12 opaque exports. Remove Cocoa/Metal type imports from the shared export
  configuration while preserving direct calls and producer-owned destruction.
  Keep the attached window in the facade for automatic UI-scale tracking.
- Forward explicit Metal, Vulkan, OpenGL, and OpenGL-fallback defines into the
  native producer build, preserving `=off` values and effective Vulkan linking.
  Export the direct dedicated-render capability queries and render-thread
  transition alongside the existing presentation-target APIs.
- Export Pixie's RGBA setter/fill and Siwin renderer frame/presentation APIs
  directly. Return `SiwinRenderer` from `newFigSiwinApp`; remove `NativeSiwinApp`
  and the scalar fused-frame adapter. Keep facade lazy setup, defaults, and
  automatic UI-scale tracking while replacing dummy presentation/frame APIs.
- Share system typeface identities and font variations between producer and
  consumers; use direct exact-file loading and sizing instead of copying
  metadata in the facade.
- Export the typed Siwin renderer's backend queries and text preferences
  directly with Binny 0.5.11. Remove native and facade forwarding APIs plus
  manual opaque-handle ownership hooks. Expose `app.renderer` from an
  ARC-managed app while retaining automatic UI-scale and frame orchestration.
- Export Pixie's pixel getter directly with shared Chroma `ColorRGBX`, keeping
  straight-alpha conversion in the dynlib facade instead of a producer adapter.
  Require Binny 0.5.10 for the imported-alias and nil-overload fixes.
- Use the direct backend-kind naming API instead of an app-specific native
  name forwarder.
- Export Siwin interactive move/resize, window-menu, and raw icon methods
  directly. Keep only facade conversions for optional positions and borrowed
  image pixels, including the distinct clear-icon call.
- Export Pixie's image factory, copy, file reader, and PNG overloads directly
  with Binny 0.5.9. Remove duplicate image setter, fill, and icon facade
  forwarders while keeping alpha and icon-format conversions.
- Reuse Bumpy, Vmath, Chroma, Rune, and stdlib Slice types in native bindings
  without boundary casts. Remove `IntSlice` and `FigSelectionRange` bridge
  aliases; text selection ranges use `Slice[int16]` directly. Export UTF-8
  constructors, scale/font helpers, Bezier overloads, Pixie codecs,
  and sink-based image uploads directly instead of maintaining duplicates.
- Export Siwin windows, events, clipboard operations, and platform methods
  directly from the native dynamic library without compiling Siwin in clients.
  Create windows with `newSiwinWindow`, then attach FigDraw rendering with
  `newFigSiwinApp(window, atlasSize, pixelScale)`; remove the legacy window
  records, pointer forwarders, and C-callback bridge while retaining semantic
  converters, constructor defaults, and the renderer ownership handle.
- Store `GlyphArrangement` source and display text as UTF-8 with sparse rune
  indexes in both static and native dynamic-library builds, reducing retained
  text-layout memory while preserving indexed rune access plus compatibility
  with sequence literals and `seq[Rune]` APIs.
- Expose explicit generated native operations for indexing, slicing, iteration,
  and compatibility conversions.

## 0.37.4

- Transform Vulkan content-clip bounds into framebuffer coordinates so translated
  views retain their text and decorations.

## 0.37.3

- Select the owning OpenGL context before image preparation, atlas rebuilds,
  rendering, and screenshots so native popups cannot redirect another window's
  atlas uploads.
- Preserve atlas pixels during growth, accept exact-width images, upload
  single-pixel images, and validate update sizes in all build modes.
- Flush pending draws before image updates and recover pixel coordinates
  correctly for non-power-of-two atlas sizes.
- Initialize atlas padding and extrude image edges; use base-level filtering to
  prevent shared mipmaps from mixing entries. Flippy atlas uploads use their base
  image; standalone textures retain mipmap support.
- Isolate pixel transfer strides and PBO bindings, establish popup draw state,
  correct transparent backdrop blur, and release replaced textures on resize.
- Add OpenGL atlas/context regressions and require graphics in Linux X11/Wayland
  CI for both GPU backends.

## 0.37.2

- Keep Vulkan atlas images and descriptor sets alive until submitted work completes.
  Atlas growth preserves existing images and accepts exact-width allocations.
- Give each recorded upload and draw its own staging/uniform slice, including blur
  passes, so later changes cannot overwrite earlier commands in the same frame.
- Keep Vulkan dispatch local to each context and its resources so creating or
  closing a popup cannot redirect another window's Vulkan calls.
- Use presentation semaphores per swapchain image, defer retired swapchain
  resources, and explicitly transition acquired images before rendering.
- Correct premultiplied image/backdrop sampling and honor nearest-neighbor atlas
  sampling. Skip backdrop copies when the swapchain cannot be a transfer source.
- Validate atlas sizes against allocation/device limits and retain Vulkan error
  checks in danger builds.
- Add Vulkan atlas, popup, blur, and resource-lifetime regressions plus optional
  synchronization validation in Linux X11/Wayland CI.
