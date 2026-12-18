import std/math

import pkg/chroma
import pkg/pixie
import pkg/vmath

import ../fonttypes
import ../imgutils
import ../shared
import ../typefaces
import ../textbackends/state
import ./pixie_raster

when figdrawTextBackend == "harfnim":
  import std/options
  import pkg/harfbuzzy/harfnim_backend as hb
else:
  import std/tables
  import pkg/harfbuzzy as hb

  var hbFontCache {.threadvar.}: Table[FontId, hb.Typeface]

  proc initHbFont(font: FigFont): hb.Typeface =
    let source = getTypefaceSource(font.typefaceId)

    if source.data.len == 0:
      raise newException(ValueError, "typeface source data is empty")

    result = hb.initTypeface(hb.initFace(hb.initBlob(source.data), source.faceIndex))
    var variations = newSeqOfCap[hb.Variation](font.variations.len)
    for variation in font.variations:
      variations.add hb.initVariation(hb.toTag(variation.tag), variation.value)
    result.font.setVariations(variations)

  proc cachedHbFont(fontId: FontId, font: FigFont): hb.Typeface =
    if fontId notin hbFontCache:
      hbFontCache[fontId] = initHbFont(font)
    hbFontCache[fontId]

proc clearGlyphIdFontCache*(fontId: FontId) =
  when figdrawTextBackend != "harfnim":
    hbFontCache.del(fontId)

proc clearGlyphIdTypefaceCache*(typefaceId: TypefaceId) =
  when figdrawTextBackend != "harfnim":
    var fontIds: seq[FontId]
    for fontId in hbFontCache.keys:
      if getFigFont(fontId).typefaceId == typefaceId:
        fontIds.add fontId
    for fontId in fontIds:
      hbFontCache.del(fontId)

proc toPath(commands: seq[hb.OutlineCommand]): Path =
  result = newPath()
  for command in commands:
    case command.kind
    of hb.OutlineCommandKind.moveTo:
      result.moveTo(command.to.x, command.to.y)
    of hb.OutlineCommandKind.lineTo:
      result.lineTo(command.to.x, command.to.y)
    of hb.OutlineCommandKind.quadraticTo:
      result.quadraticCurveTo(
        command.control1.x, command.control1.y, command.to.x, command.to.y
      )
    of hb.OutlineCommandKind.cubicTo:
      result.bezierCurveTo(
        command.control1.x, command.control1.y, command.control2.x, command.control2.y,
        command.to.x, command.to.y,
      )
    of hb.OutlineCommandKind.closePath:
      result.closePath()

proc drawGlyphPath(font: hb.Font, glyphId: FontGlyphId): Path =
  ## Unhinted outline in font units.
  font.glyphOutline(uint32(glyphId)).toPath()

when figdrawTextBackend == "harfnim":
  proc gridFittedOutline(
      font: hb.Font, glyph: hb.Codepoint, ppem: float32, hinting: hb.GlyphHinting
  ): seq[hb.OutlineCommand] =
    var outcome: hb.HintOutcome
    result = font.hintedGlyphOutline(glyph, ppem, outcome, hinting)
    if outcome notin {hb.HintOutcome.hoInterpreter, hb.HintOutcome.hoAutohint}:
      result.setLen(0)

  proc hasLightHintedOutline*(font: hb.Font, glyph: hb.Codepoint, ppem: float32): bool =
    gridFittedOutline(font, glyph, ppem, hb.GlyphHinting.light).len > 0

  proc fullHintedImageOrigin*(
      font: hb.Font, glyph: hb.Codepoint, ppem: float32
  ): Option[Vec2] =
    ## Top left of a fully hinted bitmap, in device pixels relative to
    ## the glyph baseline. Including curve control points bounds the
    ## entire outline before it is flattened for rasterization.
    let commands = gridFittedOutline(font, glyph, ppem, hb.GlyphHinting.full)
    if commands.len == 0:
      return

    var
      left = Inf.float32
      top = Inf.float32
    template includePoint(point: hb.OutlinePoint) =
      left = min(left, point.x)
      top = min(top, -point.y)

    for command in commands:
      case command.kind
      of hb.OutlineCommandKind.moveTo, hb.OutlineCommandKind.lineTo:
        includePoint(command.to)
      of hb.OutlineCommandKind.quadraticTo:
        includePoint(command.to)
        includePoint(command.control1)
      of hb.OutlineCommandKind.cubicTo:
        includePoint(command.to)
        includePoint(command.control1)
        includePoint(command.control2)
      of hb.OutlineCommandKind.closePath:
        discard
    some(vec2(floor(left), floor(top)))

func hintedGlyphBaselineY*(descentPx, imageOffsetYPx: float32): float32 {.inline.} =
  ## Distance from the top of a hinted bitmap to its baseline in device pixels.
  round(descentPx - imageOffsetYPx)

proc imageBoundsFor(path: Path, fallbackSize: Vec2): Rect =
  var bounds = path.computeBounds().snapToPixels()
  if bounds.w <= 0 or bounds.h <= 0:
    bounds = rect(0, 0, fallbackSize.x, fallbackSize.y).snapToPixels()
  bounds.w = max(bounds.w, fallbackSize.x)
  bounds.h = max(bounds.h, fallbackSize.y)
  bounds

proc renderGlyphIdGlyph*(
    imageId: ImageId,
    fontId: FontId,
    glyphId: FontGlyphId,
    glyphRect: Rect,
    descent: float32,
    imageOffset: Vec2,
    lcdFiltering = false,
    subpixelVariant = 0,
    subpixelSteps = 10,
    upload = true,
    hinting = textHinting(),
    lcdLayout = textLcdLayout(),
): Image {.discardable.} =
  ## Renders one glyph by shaped font glyph id through HarfBuzz draw callbacks.
  let
    figFont = getFigFont(fontId)
    handles =
      when figdrawTextBackend == "harfnim":
        figFont.sharedHarfnimTypeface()
      else:
        cachedHbFont(fontId, figFont)
    upem = handles.face.upem
  if upem == 0:
    return nil

  let ppem = figFont.size.getScaledFont()
  var
    path: Path
    hinted = false
  when figdrawTextBackend == "harfnim":
    if hinting != TextHinting.None:
      let glyphHinting =
        if hinting == TextHinting.Full: hb.GlyphHinting.full else: hb.GlyphHinting.light
      let commands =
        gridFittedOutline(handles.font, uint32(glyphId), ppem, glyphHinting)
      if commands.len > 0:
        path = commands.toPath()
        hinted = true
  if not hinted:
    path = handles.font.drawGlyphPath(glyphId)
  if path == nil or ($path).len == 0:
    return nil

  let
    pathScale =
      if hinted:
        1.0'f32
      else:
        ppem / upem.float32
    subpixelOffset =
      if subpixelVariant > 0:
        subpixelVariant.float32 / subpixelSteps.float32
      else:
        0.0'f32
    imageOffsetPx = imageOffset.scaled()
    originX =
      if hinted and hinting == TextHinting.Full:
        round(-imageOffsetPx.x)
      else:
        subpixelOffset - imageOffsetPx.x
    baselineY =
      if hinted:
        # The image origin lands on a whole device pixel, so a whole-pixel
        # baseline keeps hinted edges on the pixel grid.
        hintedGlyphBaselineY(descent.scaled(), imageOffsetPx.y)
      else:
        descent.scaled() - imageOffsetPx.y
    transform = translate(vec2(originX, baselineY)) * scale(vec2(pathScale, -pathScale))

  path.transform(transform)

  let
    fallbackSize = vec2(1.0'f32, 1.0'f32)
    bounds = imageBoundsFor(path, fallbackSize)
    imageWidth = max(ceil(bounds.x + bounds.w).int, 1)
    imageHeight = max(ceil(bounds.y + bounds.h).int, 1)

  if imageWidth <= 0 or imageHeight <= 0:
    return nil

  try:
    var image: Image
    if lcdFiltering:
      var coverage = newImage(lcdCoverageWidth(imageWidth), imageHeight)
      coverage.fillPath(
        path, parseSomePaint(rgba(255, 255, 255, 255)), lcdTransform(mat3())
      )
      image = lcdFromCoverage(coverage, lcdLayout)
    else:
      image = newImage(imageWidth, imageHeight)
      image.fillPath(path, parseSomePaint(rgba(255, 255, 255, 255)))

    if upload:
      loadGlyphImage(imageId, fontId, figFont.typefaceId, image)
    return image
  except PixieError:
    return nil
