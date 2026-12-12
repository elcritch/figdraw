import std/[math, unicode]

import pkg/chronicles
import pkg/pixie
import pkg/pixie/fonts

import ../fonttypes
import ../imgutils
import ../shared
import ../typefaces
import ../textbackends/state

const
  lcdFilterWeights = [8'i32, 77'i32, 86'i32, 77'i32, 8'i32]
    ## FreeType's default 5-tap LCD filter weights; they sum to 256.
  lcdPadding* = 1
    ## Device pixels added on each side of an LCD glyph image so the
    ## filter's spread into neighbouring subpixels is not clipped.

proc lcdTransform*(transform: Mat3): Mat3 =
  ## Maps a device-pixel glyph transform onto a coverage image with three
  ## columns per device pixel and `lcdPadding` pixels on the left.
  translate(vec2(3.0'f32 * lcdPadding.float32, 0.0'f32)) * scale(vec2(3.0'f32, 1.0'f32)) *
    transform

proc lcdCoverageWidth*(deviceWidth: int): int =
  ## Width of the triple-resolution coverage image for a glyph whose ink
  ## ends `deviceWidth` device pixels from its image origin.
  3 * (max(deviceWidth, 1) + 2 * lcdPadding)

proc lcdFromCoverage*(coverage: Image, layout = TextLcdLayout.Rgb): Image =
  ## Packs a coverage image drawn at three times the horizontal resolution
  ## into an LCD glyph image. Each output pixel's red, green and blue hold
  ## the FreeType-filtered coverage of its left, middle and right subpixels
  ## (right, middle and left for `Bgr`). Alpha holds the largest of the
  ## three, so the pixels stay valid premultiplied colors: backends that
  ## store the atlas with straight alpha recover each coverage as
  ## `channel * alpha`. Coverage is read from the source alpha.
  let
    srcWidth = coverage.width
    width = (srcWidth + 2) div 3
  result = newImage(max(width, 1), max(coverage.height, 1))
  if srcWidth <= 0 or coverage.height <= 0:
    return
  for y in 0 ..< coverage.height:
    let srcRow = y * srcWidth
    for x in 0 ..< width:
      var channels: array[3, uint8]
      for c in 0 .. 2:
        let center = 3 * x + c
        var sum = 0'i32
        for i, weight in lcdFilterWeights:
          let sx = center + i - 2
          if sx >= 0 and sx < srcWidth:
            sum += coverage.data[srcRow + sx].a.int32 * weight
        channels[c] = uint8(min((sum + 128'i32) shr 8, 255'i32))
      let
        alpha = max(channels[0], max(channels[1], channels[2]))
        px =
          case layout
          of TextLcdLayout.Rgb:
            rgbx(channels[0], channels[1], channels[2], alpha)
          of TextLcdLayout.Bgr:
            rgbx(channels[2], channels[1], channels[0], alpha)
      result.data[y * result.width + x] = px

proc applyLcdFilter*(
    image: var Image
) {.deprecated: "glyph images now use lcdFromCoverage for subpixel rendering".} =
  ## Applies FreeType's default 5-tap LCD filter horizontally to every
  ## channel. This only blurs a grayscale image; it is kept for callers of
  ## the old API.
  if image.width <= 0 or image.height <= 0:
    return

  let src = image.data
  var filtered = newSeq[type(src[0])](src.len)
  let maxX = image.width - 1

  for y in 0 ..< image.height:
    let rowStart = y * image.width
    for x in 0 ..< image.width:
      var sumR, sumG, sumB, sumA: int32
      for i, weight in lcdFilterWeights:
        let sx = min(max(x + i - 2, 0), maxX)
        let px = src[rowStart + sx]
        sumR += px.r.int32 * weight
        sumG += px.g.int32 * weight
        sumB += px.b.int32 * weight
        sumA += px.a.int32 * weight

      let idx = rowStart + x
      filtered[idx] = src[idx]
      filtered[idx].r = uint8((sumR + 128'i32) shr 8)
      filtered[idx].g = uint8((sumG + 128'i32) shr 8)
      filtered[idx].b = uint8((sumB + 128'i32) shr 8)
      filtered[idx].a = uint8((sumA + 128'i32) shr 8)

  image.data = move(filtered)

proc renderPixieGlyph*(
    imageId: ImageId,
    fontId: FontId,
    rune: Rune,
    glyphRect: Rect,
    lcdFiltering = false,
    subpixelVariant = 0,
    subpixelSteps = 10,
    upload = true,
    lcdLayout = textLcdLayout(),
): Image {.discardable.} =
  ## Renders one glyph through Pixie's rune-based raster path.
  let font = getPixieFont(fontId)

  var
    text = $rune
    arrangement = pixie.typeset(
      @[newSpan(text, font)],
      bounds = glyphRect.wh.scaled(),
      hAlign = CenterAlign,
      vAlign = TopAlign,
      wrap = false,
    )

  if subpixelVariant > 0:
    let subpixelOffset = subpixelVariant.float32 / subpixelSteps.float32
    for i in 0 ..< arrangement.positions.len:
      arrangement.positions[i].x += subpixelOffset

  # Both metrics are in device pixels. Keep the line origin and allow
  # descenders to extend past the font's nominal line height.
  let
    snappedBounds = arrangement.computeBounds().snapToPixels()
    height = max(font.defaultLineHeight(), snappedBounds.y + snappedBounds.h)
    bounds = rect(0, 0, snappedBounds.x + snappedBounds.w, height)

  if bounds.w <= 0 or bounds.h <= 0:
    debug "GEN IMG: ",
      rune = $rune, rectWh = repr glyphRect.wh, snapped = repr snappedBounds
    return nil

  try:
    font.paint = parseHex"FFFFFF"
    var image: Image
    if lcdFiltering:
      var coverage =
        newImage(lcdCoverageWidth(ceil(bounds.w).int), max(bounds.h.int, 1))
      coverage.fillText(arrangement, lcdTransform(mat3()))
      image = lcdFromCoverage(coverage, lcdLayout)
    else:
      image = newImage(bounds.w.int, bounds.h.int)
      image.fillText(arrangement)

    if upload:
      loadGlyphImage(imageId, fontId, getFigFont(fontId).typefaceId, image)
    return image
  except PixieError:
    return nil
