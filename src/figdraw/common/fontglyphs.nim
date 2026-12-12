import std/[hashes, sequtils, unicode]

import pkg/vmath
import pkg/pixie
import pkg/pixie/fonts

import ./imgutils
import ./shared

import ./fonttypes
import ./textbytes
import ./textbackends/state
when glyphIdRasterEnabled:
  import ./textrasters/glyphid_raster
when figdrawTextBackend == "uirelays":
  import ./textrasters/uirelays_raster
import ./textrasters/pixie_raster

{.push warning[Deprecated]: off.}
export applyLcdFilter
{.pop.}
export lcdFromCoverage, lcdTransform, lcdCoverageWidth, lcdPadding

proc clearGlyphRasterFontCache*(fontId: FontId) =
  when glyphIdRasterEnabled:
    clearGlyphIdFontCache(fontId)
  elif figdrawTextBackend == "uirelays":
    clearUirelaysFontCache(fontId)
  else:
    discard

proc clearGlyphRasterTypefaceCache*(typefaceId: TypefaceId) =
  when glyphIdRasterEnabled:
    clearGlyphIdTypefaceCache(typefaceId)
  elif figdrawTextBackend == "uirelays":
    clearUirelaysTypefaceCache(typefaceId)
  else:
    discard

type GlyphPosition* = ref object ## Represents a glyph position after typesetting.
  rasterBackend*: GlyphRasterBackend ## Rasterizer retained from the layout.
  fontId*: FontId
  glyphId*: FontGlyphId
  cluster*: uint32
  source*: GlyphSourceRange
  rune*: Rune
  isWhitespace*: bool
  hinting*: TextHinting = defaultTextHinting ## Hinting retained from the layout.
  lightHinted*: bool
  pos*: Vec2 # Where to draw the image character.
  imageOffset*: Vec2
  rect*: Rect
  descent*: float32
  lineHeight*: float32
  fill*: Fill

const glyphVariantSubpixelSteps* = 10

proc hasFullHinting*(glyph: GlyphPosition): bool {.inline.} =
  when figdrawTextBackend == "harfnim":
    glyph.hinting == TextHinting.Full and
      effectiveGlyphRaster(glyph.rasterBackend) == GlyphRasterBackend.Harfnim
  else:
    false

proc clampGlyphVariantSubpixelStep*(subpixelVariant: int): int {.inline.} =
  if subpixelVariant <= 0:
    return 0
  min(subpixelVariant, glyphVariantSubpixelSteps - 1)

proc toGlyphVariantSubpixelStep*(fractionalX: float32): int {.inline.} =
  let clamped = max(0.0'f32, min(fractionalX, 0.999'f32))
  clampGlyphVariantSubpixelStep((clamped * glyphVariantSubpixelSteps.float32).int)

proc glyphSubpixelVariant(glyph: GlyphPosition, variant: int): int {.inline.} =
  if glyph.hasFullHinting():
    0
  else:
    clampGlyphVariantSubpixelStep(variant)

proc glyphImageHash*(
    glyph: GlyphPosition,
    lcdFiltering: bool,
    lcdLayout: TextLcdLayout,
    subpixelVariant = 0,
): Hash {.inline.} =
  ## Computes the atlas key for a captured LCD layout.
  let
    variant = glyph.glyphSubpixelVariant(subpixelVariant)
    raster = effectiveGlyphRaster(glyph.rasterBackend)
  result = hash((2344, glyph.fontId, glyph.glyphId, raster, lcdFiltering, variant))
  if lcdFiltering:
    result = result !& hash(lcdLayout)
  if raster == GlyphRasterBackend.Harfnim:
    result = result !& hash(glyph.hinting)
  if lcdFiltering or raster == GlyphRasterBackend.Harfnim:
    result = !$result

proc hash*(
    glyph: GlyphPosition, lcdFiltering = false, subpixelVariant = 0
): Hash {.inline.} =
  glyph.glyphImageHash(lcdFiltering, textLcdLayout(), subpixelVariant)

proc lcdImagePadding*(lcdFiltering: bool): float32 =
  ## Image pixels left of the glyph origin in glyph images rendered with
  ## `lcdFiltering`; draw them this much further left.
  when figdrawTextBackend == "uirelays":
    0.0'f32
  else:
    if lcdFiltering: lcdPadding.float32 else: 0.0'f32

proc generateGlyphWithLcdLayout*(
    glyph: GlyphPosition,
    lcdFiltering: bool,
    lcdLayout: TextLcdLayout,
    subpixelVariant = 0,
    force = false,
    upload = true,
): Image {.discardable.} =
  ## Uses the same captured LCD layout for the cache key and rasterization.
  if glyph.isWhitespace:
    return nil

  let
    variant = glyph.glyphSubpixelVariant(subpixelVariant)
    hashFill = glyph.glyphImageHash(lcdFiltering, lcdLayout, variant)

  if (not force) and hasImage(hashFill.ImageId):
    return nil

  when glyphIdRasterEnabled:
    const glyphIdRaster =
      when figdrawTextBackend == "harfnim":
        GlyphRasterBackend.Harfnim
      else:
        GlyphRasterBackend.Harfbuzz
    if effectiveGlyphRaster(glyph.rasterBackend) == glyphIdRaster:
      return renderGlyphIdGlyph(
        hashFill.ImageId,
        glyph.fontId,
        glyph.glyphId,
        glyph.rect,
        glyph.descent,
        glyph.imageOffset,
        lcdFiltering = lcdFiltering,
        subpixelVariant = variant,
        subpixelSteps = glyphVariantSubpixelSteps,
        upload = upload,
        hinting = glyph.hinting,
        lcdLayout = lcdLayout,
      )
  when figdrawTextBackend == "uirelays":
    return
      renderUirelaysGlyph(hashFill.ImageId, glyph.fontId, glyph.rune, upload = upload)
  renderPixieGlyph(
    hashFill.ImageId,
    glyph.fontId,
    glyph.rune,
    glyph.rect,
    lcdFiltering = lcdFiltering,
    subpixelVariant = variant,
    subpixelSteps = glyphVariantSubpixelSteps,
    upload = upload,
    lcdLayout = lcdLayout,
  )

proc generateGlyph*(
    glyph: GlyphPosition,
    lcdFiltering = false,
    subpixelVariant = 0,
    force = false,
    upload = true,
): Image {.discardable.} =
  glyph.generateGlyphWithLcdLayout(
    lcdFiltering, textLcdLayout(), subpixelVariant, force, upload
  )

proc buildArrangedGlyphsForUtf8(
    runes: Utf8Runes,
    positions: openArray[Vec2],
    selectionRects: openArray[Rect],
    spans: openArray[Slice[int]],
    fonts: openArray[GlyphFont],
): seq[ArrangedGlyph] =
  ## Builds Pixie-compatible arranged glyph records from parallel glyph arrays.
  result = newSeq[ArrangedGlyph](runes.len)

  for spanIndex, span in spans:
    if spanIndex >= fonts.len:
      continue
    let
      font = fonts[spanIndex]
      start = max(span.a, 0)
      stop = min(span.b, runes.len - 1)
    if start > stop:
      continue

    var byteStart = runes.byteOffsetForRune(start)
    for idx in start .. stop:
      let
        rune = runes.bytes.runeAt(byteStart)
        byteEnd = min(byteStart + runes.bytes.runeLenAt(byteStart), runes.byteLength)
        pos =
          if idx < positions.len:
            positions[idx]
          else:
            vec2(0, 0)
        selection =
          if idx < selectionRects.len:
            selectionRects[idx]
          else:
            rect(pos.x, pos.y, 0, 0)
      result[idx] = ArrangedGlyph(
        rasterBackend: GlyphRasterBackend.Pixie,
        fontId: font.fontId,
        glyphId: syntheticFontGlyphId(font.fontId, rune),
        cluster: uint32(idx),
        source: GlyphSourceRange(
          byteStart: byteStart, byteEnd: byteEnd, runeStart: idx, runeEnd: idx + 1
        ),
        rune: rune,
        isWhitespace: rune.isSpaceRune,
        pos: pos,
        advance: vec2(selection.w, 0),
        offset: vec2(0, 0),
        imageOffset: vec2(0, 0),
        rect: selection,
      )
      byteStart = byteEnd

proc buildArrangedGlyphs*(
    runes: Utf8Runes,
    positions: openArray[Vec2],
    selectionRects: openArray[Rect],
    spans: openArray[Slice[int]],
    fonts: openArray[GlyphFont],
): seq[ArrangedGlyph] =
  ## Builds Pixie-compatible arranged glyph records from UTF-8-backed runes.
  buildArrangedGlyphsForUtf8(runes, positions, selectionRects, spans, fonts)

proc buildArrangedGlyphs*(
    runes: openArray[Rune],
    positions: openArray[Vec2],
    selectionRects: openArray[Rect],
    spans: openArray[Slice[int]],
    fonts: openArray[GlyphFont],
): seq[ArrangedGlyph] =
  ## Builds Pixie-compatible arranged glyph records from decoded runes.
  buildArrangedGlyphsForUtf8(
    initArrangementRunes(runes), positions, selectionRects, spans, fonts
  )

iterator glyphs*(arrangement: GlyphArrangement): GlyphPosition =
  var idx = 0
  let arrangedGlyphCount = arrangement.glyphCount()

  block:
    # Index the spans: `for` over a boxed field copies the whole seq.
    for i in 0 ..< arrangement.spans.len:
      let span = arrangement.spans[i]
      if span.a > span.b:
        continue
      if idx < span.a:
        idx = span.a
      if idx >= arrangedGlyphCount:
        break

      let gfont = arrangement.fonts[i]
      let spanColor =
        if i < arrangement.spanColors.len:
          arrangement.spanColors[i]
        else:
          fill(rgba(0, 0, 0, 255))
      while idx < arrangedGlyphCount and idx in span:
        let arranged =
          if arrangement.isGlyphView() or arrangement.arrangedGlyphs.len > 0:
            arrangement.arrangedGlyph(idx)
          else:
            let rune = arrangement.runes[idx]
            ArrangedGlyph(
              rasterBackend: currentGlyphRaster(),
              fontId: gfont.fontId,
              glyphId: syntheticFontGlyphId(gfont.fontId, rune),
              cluster: uint32(idx),
              source: GlyphSourceRange(runeStart: idx, runeEnd: idx + 1),
              rune: rune,
              isWhitespace: rune.isSpaceRune,
              pos: arrangement.positions[idx],
              imageOffset: vec2(0, 0),
              rect: arrangement.selectionRects[idx],
            )

        # Pixie arrangement positions are baseline positions; descentAdj stores
        # the baseline offset needed to convert to glyph image top-left.
        let descent = gfont.descentAdj

        yield GlyphPosition(
          rasterBackend: arranged.rasterBackend,
          fontId: arranged.fontId,
          glyphId: arranged.glyphId,
          cluster: arranged.cluster,
          source: arranged.source,
          rune: arranged.rune,
          isWhitespace: arranged.isWhitespace,
          hinting: arranged.hinting,
          lightHinted: arranged.lightHinted,
          pos: arranged.pos,
          imageOffset: arranged.imageOffset,
          rect: arranged.rect,
          descent: descent,
          lineHeight: gfont.lineHeight,
          fill: spanColor,
        )

        idx.inc()

proc generateGlyphImages*(arrangement: GlyphArrangement, lcdFiltering = false) =
  ## returns Glyph's hash, will generate glyph if needed
  ##
  ## Font Glyphs are generated with Bottom vAlign and Center hAlign
  ## this puts the glyphs in the right position
  ## so that the renderer doesn't need to figure out adjustments

  let lcdLayout = textLcdLayout()
  for glyph in arrangement.glyphs():
    glyph.generateGlyphWithLcdLayout(lcdFiltering, lcdLayout)

proc matchesDisplayRunes(source: Utf8Runes, display: openArray[Rune]): bool =
  if source.isNil or source.len != display.len:
    return false
  var index = 0
  for rune in source:
    if rune != display[index]:
      return false
    inc index
  true

proc pixieHasDisplayRune(text: string): bool =
  ## Match Pixie's control filtering so style metadata uses the same spans.
  var byteIndex = 0
  var rune: Rune
  while byteIndex < text.len:
    fastRuneAt(text, byteIndex, rune, true)
    if rune.uint32 >= 32 or rune == Rune(10):
      return true

proc mapPixieSourceRanges(
    glyphs: var seq[ArrangedGlyph], source: Utf8Runes, runs: openArray[StyledTextRun]
) =
  ## Pixie keeps one display rune per source rune except filtered controls.
  ## Its font-case conversion can change byte widths, so use source positions.
  let bytes = source.bytes
  var glyphIndex = 0
  for run in runs:
    var
      byteIndex = int(run.byteStart)
      runeIndex = int(run.runeStart)
    while byteIndex < int(run.byteEnd):
      let
        rune = bytes.runeAt(byteIndex)
        nextByte = min(byteIndex + max(1, bytes.runeLenAt(byteIndex)), int(run.byteEnd))
      if rune.uint32 >= 32 or rune == Rune(10):
        if glyphIndex >= glyphs.len:
          raise newException(ValueError, "Pixie display runes differ from source runs")
        glyphs[glyphIndex].source = GlyphSourceRange(
          byteStart: byteIndex,
          byteEnd: nextByte,
          runeStart: runeIndex,
          runeEnd: runeIndex + 1,
        )
        inc glyphIndex
      byteIndex = nextByte
      inc runeIndex
  if glyphIndex != glyphs.len:
    raise newException(ValueError, "Pixie display runes differ from source runs")

proc convertArrangementImpl(
    arrangement: Arrangement,
    box: Rect,
    uiSpans: openArray[(FontStyle, string)],
    hAlign: FontHorizontal,
    vAlign: FontVertical,
    gfonts: seq[GlyphFont],
    minContent, wrap: bool,
    sourceRunes: Utf8Runes,
    sourceRuns: openArray[StyledTextRun],
): GlyphArrangement =
  var
    lines = newSeqOfCap[Slice[int]](arrangement.lines.len())
    spanSlices = newSeqOfCap[Slice[int]](arrangement.spans.len())
    selectionRects = newSeqOfCap[Rect](arrangement.selectionRects.len())
    visibleFonts = newSeqOfCap[GlyphFont](arrangement.spans.len())
    visibleColors = newSeqOfCap[Fill](arrangement.spans.len())
  for line in arrangement.lines:
    lines.add line[0] .. line[1]
  for span in arrangement.spans:
    spanSlices.add span[0] .. span[1]
  for rect in arrangement.selectionRects:
    selectionRects.add rect
  for index, (style, text) in uiSpans:
    if index < gfonts.len and text.pixieHasDisplayRune():
      visibleFonts.add gfonts[index]
      visibleColors.add style.color
  if visibleFonts.len != arrangement.spans.len:
    visibleFonts = gfonts
    visibleColors = uiSpans.mapIt(it[0].color)

  let displayRunes =
    if sourceRunes.matchesDisplayRunes(arrangement.runes):
      sourceRunes
    else:
      initArrangementRunes(arrangement.runes)
  var arrangedGlyphs = buildArrangedGlyphs(
    displayRunes, arrangement.positions, selectionRects, spanSlices, visibleFonts
  )
  if not sourceRunes.isNil:
    arrangedGlyphs.mapPixieSourceRanges(sourceRunes, sourceRuns)

  result = initGlyphArrangement(
    contentHash = block:
      var h = Hash(0)
      h = h !& getContentHash(box.wh, uiSpans, hAlign, vAlign, minContent, wrap)
      h = h !& hash(figUiScale())
      !$h,
    spans = spanSlices,
    fonts = visibleFonts,
    spanColors = visibleColors,
    textLayout = FigTextLayout(
      lines: lines,
      sourceRunes: (if sourceRunes.isNil: displayRunes else: sourceRunes),
      arrangedGlyphs: arrangedGlyphs,
      runes: displayRunes,
      positions: arrangement.positions,
      selectionRects: selectionRects,
    ),
  )

proc convertArrangement*(
    arrangement: Arrangement,
    box: Rect,
    uiSpans: openArray[(FontStyle, string)],
    hAlign: FontHorizontal,
    vAlign: FontVertical,
    gfonts: seq[GlyphFont],
    minContent = false,
    wrap = false,
): GlyphArrangement =
  convertArrangementImpl(
    arrangement, box, uiSpans, hAlign, vAlign, gfonts, minContent, wrap, Utf8Runes(), []
  )

proc convertArrangementWithSource*(
    arrangement: Arrangement,
    box: Rect,
    uiSpans: openArray[(FontStyle, string)],
    hAlign: FontHorizontal,
    vAlign: FontVertical,
    gfonts: seq[GlyphFont],
    minContent, wrap: bool,
    sourceRunes: Utf8Runes,
    sourceRuns: openArray[StyledTextRun],
): GlyphArrangement =
  convertArrangementImpl(
    arrangement, box, uiSpans, hAlign, vAlign, gfonts, minContent, wrap, sourceRunes,
    sourceRuns,
  )
