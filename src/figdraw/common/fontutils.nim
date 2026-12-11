import std/[hashes, unicode]

import pkg/vmath

import ./fonttypes
import ./fontfallbacks
import ./hyphenation
import ./textbackends/state as backendState

export fontfallbacks
export hyphenation

when not glyphIdRasterEnabled and figdrawTextBackend notin ["hybrid", "uirelays"]:
  import pkg/pixie/fonts

import ./shared

import ./imgutils
import ./typefaces
import ./fontglyphs

export
  FontRef, SystemTypefaceFile, SystemTypeface, TypefaceInfo, TypefaceLocalizedName,
  TypefaceVariationAxis
export font, fontId, fontRef, loadTypeface, getTypefaceInfo, convertFont, fontWithSize
export registerStaticTypeface
export resetFontCache, getFigFont, getTypefaceSource
export hasTypeface, hasFont, hasStaticTypeface
export tryGetFigFont, tryGetTypefaceSource, tryGetTypefaceInfo
export cacheFont, defaultFontLineHeight, getLineHeightImpl, isNil, sameFontRef
export canLoadTypeface

when runtimeTextBackends:
  import ./textbackends/runtime as textBackend
elif figdrawTextBackend in ["harfbuzzy", "harfnim", "hybrid"]:
  import ./textbackends/harfbuzzy as textBackend
elif figdrawTextBackend == "uirelays":
  import ./textbackends/uirelays as textBackend
else:
  import ./textbackends/pixie as textBackend

proc clearThreadTextCaches*() =
  ## Releases text layout and hinting caches owned by the calling thread.
  ## Call when a text worker finishes its work or before the thread exits.
  when runtimeTextBackends or figdrawTextBackend in ["harfbuzzy", "harfnim", "hybrid"]:
    textBackend.clearThreadTextCaches()

proc textBackendAvailable*(backend: TextBackendKind): bool =
  ## Whether this build can use the backend on the calling thread.
  ## Runtime builds probe HarfBuzz and FriBidi without terminating on failure.
  when runtimeTextBackends:
    case backend
    of TextBackendKind.Pixie:
      true
    of TextBackendKind.Harfbuzzy, TextBackendKind.Hybrid:
      backendState.harfbuzzyAvailable()
    of TextBackendKind.Uirelays, TextBackendKind.Harfnim:
      false
  else:
    backend == selectedTextBackend()

proc trySetTextBackend*(backend: TextBackendKind): bool =
  ## Selects a backend for new layouts on this thread, leaving selection
  ## unchanged if its libraries or required symbols are unavailable.
  ## Existing layouts retain their rasterizer and remain usable.
  if textBackendAvailable(backend):
    backendState.selectTextBackend(backend)
    return true

proc setTextBackend*(backend: TextBackendKind) =
  ## Selects a backend for new layouts on this thread.
  ## Raises `ValueError` if the backend cannot be used by this build.
  if not trySetTextBackend(backend):
    var message = "text backend is unavailable: " & $backend
    raise newException(ValueError, message)

proc fs*(font: FontRef, color: Fill = fill(rgba(0, 0, 0, 255))): FontStyle =
  fs(font.font, color)

proc fsp*(font: FontRef, color: Fill, text: string): (FontStyle, string) =
  fsp(font.font, color, text)

proc span*(font: FontRef, color: Fill, text: string): (FontStyle, string) =
  span(font.font, color, text)

proc clearFontGlyphs*(font: FontRef) =
  clearFontGlyphs(font.fontId)

proc typeset*(
    box: Rect,
    uiSpans: openArray[(FontStyle, string)],
    hAlign = FontHorizontal.Left,
    vAlign = FontVertical.Top,
    minContent: bool,
    wrap: bool,
): GlyphArrangement =
  textBackend.typeset(box, uiSpans, hAlign, vAlign, minContent, wrap, true)

proc typesetForMeasurement*(
    box: Rect,
    uiSpans: openArray[(FontStyle, string)],
    hAlign = FontHorizontal.Left,
    vAlign = FontVertical.Top,
    minContent: bool,
    wrap: bool,
): GlyphArrangement =
  ## Typesets without generating or publishing glyph images.
  textBackend.typeset(box, uiSpans, hAlign, vAlign, minContent, wrap, false)

proc validateSourceSpans(
    source: Utf8Runes, runs: openArray[StyledTextRun], styles: openArray[FontStyle]
) =
  if source.isNil or runs.len == 0:
    raise newException(ValueError, "text source and runs are required")
  var nextByte = 0
  var nextRune = 0
  for run in runs:
    let
      byteStart = int(run.byteStart)
      byteEnd = int(run.byteEnd)
      runeStart = int(run.runeStart)
      runeEnd = int(run.runeEnd)
      styleIndex = int(uint32(run.styleId))
    if byteStart != nextByte or runeStart != nextRune or byteEnd < byteStart or
        runeEnd < runeStart or byteEnd > source.byteLength or runeEnd > source.len or
        styleIndex >= styles.len or source.byteOffsetForRune(runeStart) != byteStart or
        source.byteOffsetForRune(runeEnd) != byteEnd:
      raise newException(ValueError, "text runs must cover whole UTF-8 runes in order")
    nextByte = byteEnd
    nextRune = runeEnd
  if nextByte != source.byteLength or nextRune != source.len:
    raise newException(ValueError, "text runs must cover the whole source")

proc typesetSourceSpans*(
    box: Rect,
    source: Utf8Runes,
    runs: openArray[StyledTextRun],
    styles: openArray[FontStyle],
    hAlign = FontHorizontal.Left,
    vAlign = FontVertical.Top,
    minContent: bool,
    wrap: bool,
): GlyphArrangement =
  ## Typesets compact styled ranges from one shared immutable UTF-8 source.
  ## Runs must be ordered and cover every source rune exactly once.
  source.validateSourceSpans(runs, styles)
  textBackend.typesetSourceSpans(
    box, source, runs, styles, hAlign, vAlign, minContent, wrap, true
  )

proc typesetSourceSpansForMeasurement*(
    box: Rect,
    source: Utf8Runes,
    runs: openArray[StyledTextRun],
    styles: openArray[FontStyle],
    hAlign = FontHorizontal.Left,
    vAlign = FontVertical.Top,
    minContent: bool,
    wrap: bool,
): GlyphArrangement =
  ## Measures styled ranges without publishing glyph images.
  source.validateSourceSpans(runs, styles)
  textBackend.typesetSourceSpans(
    box, source, runs, styles, hAlign, vAlign, minContent, wrap, false
  )

proc typesetStyled*(
    box: Rect,
    uiSpans: openArray[(FontStyle, string)],
    hAlign = FontHorizontal.Left,
    vAlign = FontVertical.Top,
    minContent: bool,
    wrap: bool,
): GlyphArrangement =
  textBackend.typeset(box, uiSpans, hAlign, vAlign, minContent, wrap, true)

proc typesetStyledForMeasurement*(
    box: Rect,
    uiSpans: openArray[(FontStyle, string)],
    hAlign = FontHorizontal.Left,
    vAlign = FontVertical.Top,
    minContent: bool,
    wrap: bool,
): GlyphArrangement =
  textBackend.typeset(box, uiSpans, hAlign, vAlign, minContent, wrap, false)

proc typeset*(
    box: Rect,
    uiSpans: openArray[(FigFont, string)],
    hAlign = FontHorizontal.Left,
    vAlign = FontVertical.Top,
    minContent: bool,
    wrap: bool,
): GlyphArrangement =
  var styled = newSeqOfCap[(FontStyle, string)](uiSpans.len)
  for (font, text) in uiSpans:
    styled.add((fs(font), text))
  result = typeset(box, styled, hAlign, vAlign, minContent, wrap)

proc typesetForMeasurement*(
    box: Rect,
    font: FigFont,
    text: string,
    hAlign = FontHorizontal.Left,
    vAlign = FontVertical.Top,
    minContent: bool,
    wrap: bool,
): GlyphArrangement =
  typesetForMeasurement(box, [(font.fs(), text)], hAlign, vAlign, minContent, wrap)

proc typeset*(
    box: Rect,
    font: FigFont,
    text: string,
    hAlign = FontHorizontal.Left,
    vAlign = FontVertical.Top,
    minContent: bool,
    wrap: bool,
): GlyphArrangement =
  typeset(box, [(font, text)], hAlign, vAlign, minContent, wrap)

proc typeset*(
    box: Rect,
    uiSpans: openArray[(FontRef, string)],
    hAlign = FontHorizontal.Left,
    vAlign = FontVertical.Top,
    minContent: bool,
    wrap: bool,
): GlyphArrangement =
  var styled = newSeqOfCap[(FontStyle, string)](uiSpans.len)
  for (font, text) in uiSpans:
    styled.add((fs(font), text))
  result = typeset(box, styled, hAlign, vAlign, minContent, wrap)

proc typesetForMeasurement*(
    box: Rect,
    font: FontRef,
    text: string,
    hAlign = FontHorizontal.Left,
    vAlign = FontVertical.Top,
    minContent: bool,
    wrap: bool,
): GlyphArrangement =
  typesetForMeasurement(box, font.font, text, hAlign, vAlign, minContent, wrap)

proc placeGlyphs*(
    style: FontStyle,
    glyphs: openArray[(Rune, Vec2)],
    origin: GlyphOrigin = GlyphTopLeft,
): GlyphArrangement =
  ## Builds a glyph arrangement using explicit positions for each glyph.
  ## `origin` controls whether positions are the glyph's top-left or baseline.
  threadEffects:
    AppMainThread

  result = GlyphArrangement()
  if glyphs.len == 0:
    return

  let hinting =
    when figdrawTextBackend == "harfnim":
      textHinting()
    else:
      TextHinting.Light

  when not glyphIdRasterEnabled and figdrawTextBackend notin ["hybrid", "uirelays"]:
    let fontInfo = glyphFontFor(style.font)
    let cachedFont = (font: fontInfo.font, glyph: fontInfo.glyph)

  var
    contentHash = Hash(0)
    byteOffset = 0
    sourceText = newStringOfCap(glyphs.len)
    glyphText = newStringOfCap(glyphs.len)

  for glyphIndex, (rune, pos) in glyphs:
    let resolved =
      when figdrawTextBackend == "harfnim":
        textBackend.resolvePlacedGlyph(style.font, rune, hinting)
      elif glyphIdRasterEnabled or figdrawTextBackend in ["hybrid", "uirelays"]:
        textBackend.resolvePlacedGlyph(style.font, rune)
      else:
        (
          glyphFont: cachedFont.glyph,
          glyphId: syntheticFontGlyphId(cachedFont.glyph.fontId, rune),
          advance: cachedFont.font.typeface.getAdvance(rune) * cachedFont.font.scale,
          imageOffset: vec2(0, 0),
          skipsRaster: rune.isWhiteSpace,
          hinting: TextHinting.Light,
          lightHinted: false,
        )
    let baselineOffset = resolved.glyphFont.descentAdj
    var baselinePos = pos
    if origin == GlyphTopLeft:
      baselinePos.y = pos.y + baselineOffset

    let drawPos = vec2(baselinePos.x, baselinePos.y - baselineOffset)
    let selection =
      rect(drawPos.x, drawPos.y, resolved.advance, resolved.glyphFont.lineHeight)
    let runeByteLength = ($rune).len

    if result.fonts.len == 0 or result.fonts[^1] != resolved.glyphFont:
      result.edit().fonts.add resolved.glyphFont
      result.edit().spanColors.add style.color
      result.edit().spans.add glyphIndex .. glyphIndex
    else:
      result.edit().spans[^1].b = glyphIndex

    sourceText.add rune
    result.edit().arrangedGlyphs.add ArrangedGlyph(
      rasterBackend: backendState.currentGlyphRaster(),
      fontId: resolved.glyphFont.fontId,
      glyphId: resolved.glyphId,
      cluster: uint32(glyphIndex),
      source: GlyphSourceRange(
        byteStart: byteOffset,
        byteEnd: byteOffset + runeByteLength,
        runeStart: glyphIndex,
        runeEnd: glyphIndex + 1,
      ),
      rune: rune,
      isWhitespace: resolved.skipsRaster,
      hinting: resolved.hinting,
      lightHinted: resolved.lightHinted,
      pos: baselinePos,
      advance: vec2(resolved.advance, 0),
      offset: vec2(0, 0),
      imageOffset: resolved.imageOffset,
      rect: selection,
    )
    glyphText.add rune
    result.edit().positions.add baselinePos
    result.edit().selectionRects.add selection
    byteOffset += runeByteLength

    contentHash =
      contentHash !&
      hash(
        (
          resolved.glyphFont.fontId,
          resolved.glyphId,
          rune,
          pos.x,
          pos.y,
          origin,
          style.color,
          figUiScale(),
        )
      )

  result.sourceRunes = initArrangementRunes(sourceText)
  result.runes = initArrangementRunes(glyphText)
  result.lines = @[0 .. glyphs.len - 1]
  when runtimeTextBackends:
    result.contentHash = hash((!$contentHash, selectedTextBackend()))
  elif figdrawTextBackend == "harfnim":
    result.contentHash = hash((!$contentHash, hinting))
  else:
    result.contentHash = !$contentHash

  var
    minX = float32.high
    minY = float32.high
    maxX = -float32.high
    maxY = -float32.high
  for rectIndex in 0 ..< result.selectionRects.len:
    let rect = result.selectionRects[rectIndex]
    minX = min(minX, rect.x)
    minY = min(minY, rect.y)
    maxX = max(maxX, rect.x + rect.w)
    maxY = max(maxY, rect.y + rect.h)
  if result.selectionRects.len > 0:
    let boundingScaled = rect(minX, minY, maxX - minX, maxY - minY)
    result.bounding = boundingScaled
    result.minSize = result.bounding.wh
    result.maxSize = result.bounding.wh

  result.generateGlyphImages()

proc placeGlyphs*(
    font: FigFont, glyphs: openArray[(Rune, Vec2)], origin: GlyphOrigin = GlyphTopLeft
): GlyphArrangement =
  result = placeGlyphs(fs(font), glyphs, origin)

proc placeGlyphs*(
    font: FontRef, glyphs: openArray[(Rune, Vec2)], origin: GlyphOrigin = GlyphTopLeft
): GlyphArrangement =
  result = placeGlyphs(fs(font), glyphs, origin)

proc placeStyledGlyphs*(
    style: FontStyle,
    glyphs: openArray[(Rune, Vec2)],
    origin: GlyphOrigin = GlyphTopLeft,
): GlyphArrangement =
  ## ABI-stable entry point for explicitly styled glyph placement.
  placeGlyphs(style, glyphs, origin)
