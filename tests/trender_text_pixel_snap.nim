import std/[os, unittest]

import pkg/chroma
import pkg/pixie

import figdraw/commons
import figdraw/fignodes
import figdraw/figrender
import figdraw/common/fontutils
import figdraw/common/typefaces

import ./siwin_test_utils

const
  TextValue = "Theme Scale UI Settings"
  RegionW = 300
  RegionH = 40

proc textRenders(origin: Vec2, text: string): proc(w, h: float32): Renders {.closure.} =
  ## A white window with one line of dark text whose box starts at `origin`.
  result = proc(w, h: float32): Renders =
    setFigDataDir(getCurrentDir() / "data")
    let
      typefaceId =
        loadTypeface("Ubuntu.ttf", readFile(figDataDir() / "Ubuntu.ttf"), TTF)
      font = FigFont(typefaceId: typefaceId, size: 13.0'f32)
      box = rect(origin.x, origin.y, 260, 20)
      layout = typeset(
        rect(0, 0, box.w, box.h),
        [(fs(font, fill(rgba(20, 20, 20, 255))), text)],
        hAlign = Left,
        vAlign = Top,
        minContent = false,
        wrap = false,
      )
    var list = RenderList()
    discard list.addRoot(
      Fig(
        kind: nkRectangle,
        zlevel: 0.ZLevel,
        screenBox: rect(0, 0, w, h),
        fill: rgba(255, 255, 255, 255),
      )
    )
    discard list.addRoot(
      Fig(kind: nkText, zlevel: 0.ZLevel, screenBox: box, textLayout: layout)
    )
    result = Renders(layers: initOrderedTable[ZLevel, RenderList]())
    result.layers[0.ZLevel] = list

proc renderAt(origin: Vec2, name: string, text = TextValue): Image =
  let outPath = ensureTestOutputDir() / name
  renderAndScreenshotOnce(
    makeRenders = textRenders(origin, text),
    outputPath = outPath,
    windowW = 320,
    windowH = 80,
    title = "figdraw test: text pixel snapping",
  )

proc luma(px: ColorRGBX): int =
  (px.r.int + px.g.int + px.b.int) div 3

proc maxDifference(a, b: Image, x0, y0: int): int =
  for y in y0 ..< y0 + RegionH:
    for x in x0 ..< x0 + RegionW:
      result = max(result, abs(a[x, y].luma - b[x, y].luma))

proc edgeEnergy(img: Image, x0, y0: int): int =
  ## Total horizontal contrast; blurred glyphs have less.
  for y in y0 ..< y0 + RegionH:
    for x in x0 ..< x0 + RegionW - 1:
      result += abs(img[x + 1, y].luma - img[x, y].luma)

proc subpixelPositioningSupported(): bool =
  ## Metal and the software renderer ignore subpixel positioning. Metal builds
  ## render through `renderAndScreenshotOnce`'s offscreen Metal renderer even
  ## when OpenGL is forced, so they never exercise snapping here.
  when UseMetalBackend:
    false
  else:
    PreferredBackendKind != rbSoftware

suite "text pixel snapping":
  setup:
    setFigUiScale(1.0'f32)
    putEnv("FIGDRAW_TEXT_SUBPIXEL_POSITIONING", "1")
    putEnv("FIGDRAW_TEXT_SUBPIXEL_GLYPH_VARIANTS", "1")
  teardown:
    delEnv("FIGDRAW_TEXT_SUBPIXEL_POSITIONING")
    delEnv("FIGDRAW_TEXT_SUBPIXEL_GLYPH_VARIANTS")

  test "subpixel glyphs snap text boxes at fractional rows to device rows":
    block render:
      if not subpixelPositioningSupported():
        skip()
        break render
      var aligned, fractional: Image
      try:
        aligned = renderAt(vec2(10.0, 20.0), "text_snap_row_aligned.png")
        fractional = renderAt(vec2(10.0, 20.3), "text_snap_row_fractional.png")
      except ValueError:
        skip()
        break render
      check maxDifference(aligned, fractional, 8, 16) <= 8

  test "subpixel glyphs stay sharp in text boxes at fractional columns":
    block render:
      if not subpixelPositioningSupported():
        skip()
        break render
      var aligned, fractional: Image
      try:
        aligned = renderAt(vec2(10.0, 20.0), "text_snap_column_aligned.png")
        fractional = renderAt(vec2(10.5, 20.0), "text_snap_column_fractional.png")
      except ValueError:
        skip()
        break render
      let
        alignedEnergy = aligned.edgeEnergy(8, 16)
        fractionalEnergy = fractional.edgeEnergy(8, 16)
      checkpoint "aligned=" & $alignedEnergy & " fractional=" & $fractionalEnergy
      check alignedEnergy > 0
      check fractionalEnergy.float >= alignedEnergy.float * 0.9

  when figdrawTextBackend == "harfnim":
    test "fully hinted glyphs snap fractional rows and columns in both subpixel modes":
      let originalHinting = textHinting()
      defer:
        setTextHinting(originalHinting)
      setTextHinting(TextHinting.Full)
      for variants in ["0", "1"]:
        putEnv("FIGDRAW_TEXT_SUBPIXEL_GLYPH_VARIANTS", variants)
        var aligned, fractional: Image
        try:
          aligned =
            renderAt(vec2(10.0, 20.0), "text_full_aligned_" & variants & ".png", "H")
          fractional =
            renderAt(vec2(10.3, 20.3), "text_full_fractional_" & variants & ".png", "H")
        except ValueError:
          skip()
          break
        check aligned.edgeEnergy(8, 16) > 0
        check maxDifference(aligned, fractional, 8, 16) <= 1

suite "standard text pixel snapping":
  setup:
    setFigUiScale(1.0'f32)
    delEnv("FIGDRAW_TEXT_SUBPIXEL_POSITIONING")
    delEnv("FIGDRAW_TEXT_SUBPIXEL_GLYPH_VARIANTS")

  test "standard glyphs in text boxes at fractional rows land on device rows":
    block render:
      var aligned, fractional: Image
      try:
        aligned = renderAt(vec2(10.0, 20.0), "text_standard_row_aligned.png")
        fractional = renderAt(vec2(10.0, 20.3), "text_standard_row_fractional.png")
      except ValueError:
        skip()
        break render
      check maxDifference(aligned, fractional, 8, 16) <= 8

  test "standard glyphs stay sharp in text boxes at fractional columns":
    block render:
      var aligned, fractional: Image
      try:
        # One glyph: inside a line, later glyphs already sit at fractional
        # advances, so only the box offset differs between the two renders.
        aligned = renderAt(vec2(10.0, 20.0), "text_standard_column_aligned.png", "H")
        fractional =
          renderAt(vec2(10.5, 20.0), "text_standard_column_fractional.png", "H")
      except ValueError:
        skip()
        break render
      let
        alignedEnergy = aligned.edgeEnergy(8, 16)
        fractionalEnergy = fractional.edgeEnergy(8, 16)
      checkpoint "aligned=" & $alignedEnergy & " fractional=" & $fractionalEnergy
      check alignedEnergy > 0
      check fractionalEnergy.float >= alignedEnergy.float * 0.9
