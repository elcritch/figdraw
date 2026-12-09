## SVG paint resources adapted from Merenda.
## Covered by FigDraw's MIT license.

import std/[hashes, math, strutils, tables]

import pkg/pixie

import ../fignodes
from ../common/fonttypes import
  fs, layoutContentSize, arrangedGlyphs, positions, selectionRects, bounding, maxSize,
  minSize
from ../common/fontutils import typeset
from ../common/typefaces import FontRef, font, fontRef, fontId, getFigFont
import ../utils/drawmeshes
import ./[svgpathloader, svgfields, svgstrokes, svgraster]

const
  DefaultSvgMtsdfLongEdge* = 192
  DefaultSvgMtsdfMinimumShortEdge* = 48
  DefaultSvgMtsdfPixelRange* = 6.0

type
  SvgMtsdfError* = object of CatchableError
    ## Raised when SVG path loading or MTSDF generation fails.

  SvgRenderMode* = enum
    srmMtsdf ## Use vector primitives and MTSDF fields.
    srmRaster ## Cache each ordinary fill and stroke as a cropped RGBA image.

  SvgLayerKind* = enum
    slkMtsdfFill
    slkMtsdfStroke
    slkStrokePath
    slkStrokeMesh
    slkCircle
    slkEllipse
    slkRectangle
    slkRasterGroup
    slkGroupStart
    slkGroupEnd
    slkText

  SvgFontResolver* = proc(family: string, size: float32): FontRef {.closure.}
    ## Selects a registered font for the requested family and SVG pixel size.

  SvgPathSegmentKind* = enum
    spsLine
    spsQuadratic
    spsCubic

  SvgStrokeCap* = enum
    svcButt
    svcRound
    svcSquare

  SvgStrokeJoin* = enum
    svjMiter
    svjRound
    svjBevel

  SvgPathSegment* = object ## One stroked path segment in SVG document coordinates.
    kind*: SvgPathSegmentKind
    start*, control1*, control2*, stop*: Vec2

  SvgAffineTransform* = object ## A 2D affine transform in SVG document coordinates.
    a*, b*, c*, d*, tx*, ty*: float32

  SvgCoverageCache = object
    scale: float32
    image: ImageRef
    frame: Rect

  SvgMeshCache = ref object
    path: Path
    sourcePath: Path
    sourceTransform: SvgAffine
    width, miterLimit, dashOffset: float32
    cap: LineCap
    join: LineJoin
    dashes: seq[float32]
    key: string
    documentScale, requestedRange: float64
    adaptive: bool
    coverage: seq[SvgCoverageCache]
    image: ImageRef
    frame: Rect
    pixelRange: float32

  SvgLayer* = object ## One ordered SVG paint operation or group boundary.
    paint*: Color
    transform*: SvgAffineTransform
    meshCache: SvgMeshCache
    case kind*: SvgLayerKind
    of slkMtsdfFill, slkMtsdfStroke:
      image*: ImageRef
      frame*: Rect
      pixelRange*: float32
      mtsdfStrokeWidth*: float32
    of slkStrokeMesh:
      meshOps*: seq[DrawableOp]
      meshStrokeWidth*: float32 ## Approximate stroke width in document coordinates.
    of slkStrokePath:
      segments*: seq[SvgPathSegment]
      strokeWidth*: float32
      strokeCap*: SvgStrokeCap
      strokeJoin*: SvgStrokeJoin
      dashArray*: seq[float32]
      dashOffset*: float32
    of slkRasterGroup:
      rasterImage*, tintImage*: ImageRef
      rasterFrame*: Rect
    of slkGroupStart:
      groupOpacity*: float32 ## Opacity applied once to all layers until its group end.
    of slkGroupEnd:
      discard
    of slkText:
      textLayout*: GlyphArrangement
      textBounds*: Rect
    of slkCircle, slkEllipse, slkRectangle:
      primitiveBounds*: Rect
      drawsFill*, drawsStroke*: bool
      strokePaint*: Color
      localStrokeWidth*: float32

  SvgMtsdfResource* = object
    ## Reusable ordered vector and MTSDF layers generated from an SVG.
    layers*: seq[SvgLayer]
    textFonts: Table[FontId, FontRef]
    elementCount*: Natural
    size*: Vec2

  PreparedSvgImage = object
    layer: int
    name: string
    pixels, tintPixels: Image

  PreparedSvgText = object
    beforeLayer: int
    element: ParsedSvgElement

  PreparedSvgMtsdfResource* = object
    ## CPU-side SVG layers and pixels. Contains no registered image or font handles.
    resource: SvgMtsdfResource
    images: seq[PreparedSvgImage]
    texts: seq[PreparedSvgText]

proc size*(prepared: PreparedSvgMtsdfResource): Vec2 =
  ## The document size before the resource is installed on its owner thread.
  prepared.resource.size

proc fieldDimensions(
    width, height: float32, longEdge, minimumShortEdge: Positive
): tuple[width, height: int] =
  if width <= 0.0'f32 or height <= 0.0'f32:
    raise newException(PixieError, "SVG has empty bounds")

  let
    aspect = width / height
    shortest = min(minimumShortEdge.int, longEdge.int)
  if aspect >= 1.0'f32:
    result.width = longEdge
    result.height = max(shortest, int(round(longEdge.float32 / aspect)))
  else:
    result.width = max(shortest, int(round(longEdge.float32 * aspect)))
    result.height = longEdge

proc raiseSvgMtsdfError(message: string) {.noinline, noreturn.} =
  raise newException(SvgMtsdfError, message)

proc layerName(name: string, index, count: int): string =
  if name.len == 0:
    return ""
  if count == 1:
    return name
  name & ":" & $index

proc hasArea(path: Path): bool =
  if path.isNil:
    return
  let bounds = path.computeBounds()
  bounds.w > 0.0'f32 and bounds.h > 0.0'f32

proc toSegment(segment: svgpathloader.SvgStrokeSegment): SvgPathSegment =
  let kind =
    case segment.kind
    of sskLine: spsLine
    of sskQuadratic: spsQuadratic
    of sskCubic: spsCubic
  SvgPathSegment(
    kind: kind,
    start: segment.start,
    control1: segment.control1,
    control2: segment.control2,
    stop: segment.stop,
  )

proc toStrokeCap(value: svgpathloader.SvgStrokeCap): SvgStrokeCap =
  case value
  of sscButt: svcButt
  of sscRound: svcRound
  of sscSquare: svcSquare

proc toStrokeJoin(value: svgpathloader.SvgStrokeJoin): SvgStrokeJoin =
  case value
  of ssjMiter: svjMiter
  of ssjRound: svjRound
  of ssjBevel: svjBevel

proc toAffine(value: SvgAffine): SvgAffineTransform =
  SvgAffineTransform(
    a: value.a, b: value.b, c: value.c, d: value.d, tx: value.tx, ty: value.ty
  )

proc newMtsdfLayer(
    prepared: var PreparedSvgMtsdfResource,
    path: Path,
    windingRule: WindingRule,
    paint: Color,
    name: string,
    imageIndex, imageCount: int,
    documentScale, pixelRange: float64,
    adaptive: bool,
): SvgLayer =
  let field =
    generateSvgField(path, windingRule, documentScale, pixelRange, adaptive = adaptive)
  prepared.images.add PreparedSvgImage(
    layer: prepared.resource.layers.len,
    name: layerName(name, imageIndex, imageCount),
    pixels: field.image,
  )
  SvgLayer(
    kind: slkMtsdfFill, paint: paint, frame: field.frame, pixelRange: field.pixelRange
  )

proc matrix(value: SvgAffine): Mat3 =
  result = mat3()
  result[0, 0] = value.a
  result[0, 1] = value.b
  result[1, 0] = value.c
  result[1, 1] = value.d
  result[2, 0] = value.tx
  result[2, 1] = value.ty

proc lineCap(value: svgpathloader.SvgStrokeCap): LineCap =
  case value
  of sscButt: ButtCap
  of sscRound: RoundCap
  of sscSquare: SquareCap

proc lineJoin(value: svgpathloader.SvgStrokeJoin): LineJoin =
  case value
  of ssjMiter: MiterJoin
  of ssjRound: RoundJoin
  of ssjBevel: BevelJoin

proc nativeStroke(element: ParsedSvgElement): bool =
  ## Independent GPU ops are safe for one undashed segment. Rounded
  ## translucent caps need a union outline to avoid blending more than once.
  if element.sourceStrokeSegments.len != 1:
    return false
  if element.strokeColor.a < 1 and element.strokeCap != sscButt:
    return false
  if element.strokeDashArray.len > 0:
    if element.sourceStrokeSegments[0].kind != sskLine or element.strokeColor.a < 1:
      return false
    for dash in element.strokeDashArray:
      if dash <= 0:
        return false
  true

proc needsRaster(element: ParsedSvgElement): bool =
  element.fillPaintValue.startsWith("url(") or
    element.strokePaintValue.startsWith("url(") or element.clipPathIds.len > 0 or
    element.maskIds.len > 0

proc rasterizeRange(
    document: ParsedSvgDocument,
    first, last, skipStarts, keepEnds: int,
    longEdge: Positive,
): tuple[image, tintImage: Image, frame: Rect] =
  ## Isolate a raster subtree from enclosing GPU opacity groups. Preserve
  ## nested effects within it, but leave ancestor opacity to the renderer.
  var isolated = ParsedSvgDocument(
    width: document.width,
    height: document.height,
    viewportSize: document.viewportSize,
    root: document.root,
    elements: document.elements[first .. last],
  )
  isolated.elements[0].compositeGroupStarts =
    isolated.elements[0].compositeGroupStarts[skipStarts .. ^1]
  isolated.elements[^1].compositeGroupEnds = keepEnds
  rasterizeSvgElements(isolated, 0, isolated.elements.high, longEdge)

proc primitiveLayer(element: ParsedSvgElement, kind: static[SvgLayerKind]): SvgLayer =
  SvgLayer(
    kind: kind,
    paint: element.fillColor,
    transform: (
      when kind == slkCircle:
        element.primitiveTransform.toAffine()
      else: element.sourceTransform.toAffine()
    ),
    primitiveBounds: element.strokePath.computeBounds(),
    drawsFill: element.hasFill,
    drawsStroke: element.hasStroke,
    strokePaint: element.strokeColor,
    localStrokeWidth: element.primitiveStrokeWidth,
  )

proc meshFallback*(
    layer: SvgLayer
): tuple[image: ImageRef, frame: Rect, pixelRange: float32] =
  ## Lazily create and retain the union field for translucent stroke tints.
  if layer.kind notin {slkStrokePath, slkStrokeMesh} or layer.meshCache.isNil:
    raiseSvgMtsdfError("SVG layer has no stroke union fallback")
  let cache = layer.meshCache
  if cache.image.isNil:
    if cache.documentScale <= 0:
      raiseSvgMtsdfError("SVG MTSDF dimensions must exceed the pixel range")
    if cache.path.isNil:
      cache.path = strokeOutline(
        cache.sourcePath, cache.width, cache.cap, cache.join, cache.miterLimit,
        cache.dashes, cache.dashOffset,
      )
      cache.path.transform(cache.sourceTransform.matrix())
    let field = generateSvgField(
      cache.path,
      NonZero,
      cache.documentScale,
      cache.requestedRange,
      adaptive = cache.adaptive,
    )
    cache.image = imageRef(imgId(cache.key), field.image)
    cache.frame = field.frame
    cache.pixelRange = field.pixelRange
  (cache.image, cache.frame, cache.pixelRange)

proc meshCoverage*(
    layer: SvgLayer, screenScale: float32
): tuple[image: ImageRef, frame: Rect] =
  ## Cached antialiased union coverage for a thin connected stroke. Resolution
  ## follows the target scale in power-of-two tiers, with a 2048px texture cap.
  ## Retain every requested tier so nodes from earlier lists keep valid IDs.
  if layer.kind != slkStrokeMesh or layer.meshCache.isNil:
    raiseSvgMtsdfError("SVG layer has no stroke coverage fallback")
  if screenScale <= 0 or screenScale.classify in {fcNan, fcInf, fcNegInf}:
    raiseSvgMtsdfError("SVG coverage scale must be finite and positive")
  let cache = layer.meshCache
  let bounds = cache.path.computeBounds()
  let tier = clamp(ceil(log2(screenScale)).int, -8, 8)
  let factor = min(pow(2'f32, tier.float32), 2040'f32 / max(bounds.w, bounds.h))
  for entry in cache.coverage:
    if entry.scale == factor:
      return (entry.image, entry.frame)
  # Snap the texture frame, not the geometry; the path retains subpixel edges.
  let origin = vec2(floor(bounds.x * factor), floor(bounds.y * factor)) - vec2(2)
  let width = max(1, int(ceil((bounds.x + bounds.w) * factor) - origin.x) + 2)
  let height = max(1, int(ceil((bounds.y + bounds.h) * factor) - origin.y) + 2)
  let image = newImage(width, height)
  image.fillPath(
    cache.path, color(1, 1, 1, 1), translate(-origin) * scale(vec2(factor)), NonZero
  )
  let entry = SvgCoverageCache(
    scale: factor,
    image: imageRef(imgId(cache.key & ":coverage:" & $tier), image),
    frame: rect(
      origin.x / factor,
      origin.y / factor,
      width.float32 / factor,
      height.float32 / factor,
    ),
  )
  cache.coverage.add entry
  (entry.image, entry.frame)

proc rasterPathLayer(
    prepared: var PreparedSvgMtsdfResource,
    path: Path,
    windingRule: WindingRule,
    paint: Color,
    name: string,
    imageIndex, imageCount: int,
    documentScale: float32,
): SvgLayer =
  let bounds = path.computeBounds()
  let origin =
    vec2(floor(bounds.x * documentScale), floor(bounds.y * documentScale)) - vec2(2)
  let width = max(1, int(ceil((bounds.x + bounds.w) * documentScale) - origin.x) + 2)
  let height = max(1, int(ceil((bounds.y + bounds.h) * documentScale) - origin.y) + 2)
  let transform = translate(-origin) * scale(vec2(documentScale))
  let image = newImage(width, height)
  let tint = newImage(width, height)
  image.fillPath(path, paint, transform, windingRule)
  tint.fillPath(path, color(1, 1, 1, paint.a), transform, windingRule)
  prepared.images.add PreparedSvgImage(
    layer: prepared.resource.layers.len,
    name: layerName(name, imageIndex, imageCount),
    pixels: image,
    tintPixels: tint,
  )
  SvgLayer(
    kind: slkRasterGroup,
    rasterFrame: rect(
      origin.x / documentScale,
      origin.y / documentScale,
      width.float32 / documentScale,
      height.float32 / documentScale,
    ),
  )

proc fitTextSpacing(layout: var GlyphArrangement, width, target: float32): float32 =
  var gaps = 0
  for index in 1 ..< layout.arrangedGlyphs.len:
    if layout.arrangedGlyphs[index].cluster != layout.arrangedGlyphs[index - 1].cluster:
      inc gaps
  if gaps == 0:
    return width
  let step = (target - width) / gaps.float32
  var shift = 0.0'f32
  for index, glyph in layout.edit().arrangedGlyphs.mpairs:
    if index > 0 and glyph.cluster != layout.arrangedGlyphs[index - 1].cluster:
      shift += step
    glyph.pos.x += shift
    glyph.rect.x += shift
    layout.edit().positions[index].x += shift
    layout.edit().selectionRects[index].x += shift
  layout.edit().maxSize.x = target
  layout.edit().minSize.x = target
  layout.edit().bounding.w = max(0.0'f32, layout.bounding.w + target - width)
  layout.contentHash = !$(layout.contentHash !& hash(target))
  target

proc addSvgText(
    resource: var SvgMtsdfResource,
    element: ParsedSvgElement,
    resolveFont: SvgFontResolver,
) =
  if resolveFont.isNil:
    raiseSvgMtsdfError("SVG text requires a font resolver")
  let text = element.text
  let textFont = resolveFont(text.fontFamily, text.fontSize)
  if textFont.isNil:
    raiseSvgMtsdfError("SVG text font is unavailable: " & text.fontFamily)
  let style = fs(textFont.font, fill(element.fillColor.rgba))
  var layout =
    typeset(rect(0, 0, 0, 0), [(style, text.value)], minContent = true, wrap = false)
  if layout.arrangedGlyphs.len == 0:
    return
  resource.textFonts[textFont.fontId] = textFont
  for fontIndex in 0 ..< layout.fonts.len:
    let glyphFont = layout.fonts[fontIndex]
    if glyphFont.fontId notin resource.textFonts:
      resource.textFonts[glyphFont.fontId] = fontRef(getFigFont(glyphFont.fontId))

  let height = layout.bounding.h
  var width = layout.layoutContentSize().x
  var scaleX = 1.0'f32
  if text.length > 0 and width > 0:
    if text.scaleGlyphs:
      scaleX = text.length / width
      width = text.length
    else:
      width = layout.fitTextSpacing(width, text.length)
  let x = text.origin.x - width * text.anchor
  let y = text.origin.y - layout.arrangedGlyphs[0].pos.y
  var transform = element.sourceTransform.toAffine()
  transform.tx += transform.a * x + transform.c * y
  transform.ty += transform.b * x + transform.d * y
  transform.a *= scaleX
  transform.b *= scaleX
  resource.layers.add SvgLayer(
    kind: slkText,
    paint: element.fillColor,
    transform: transform,
    textLayout: move layout,
    textBounds: rect(0, 0, width / scaleX, height),
  )

proc prepareSvgMtsdfResource*(
    svgData: string,
    name = "",
    longEdge: Positive = DefaultSvgMtsdfLongEdge,
    minimumShortEdge: Positive = DefaultSvgMtsdfMinimumShortEdge,
    pixelRange = DefaultSvgMtsdfPixelRange,
    adaptive = true,
    renderMode = srmMtsdf,
): PreparedSvgMtsdfResource {.gcsafe.} =
  ## Parses and prepares geometry and image pixels without thread-owned handles.
  ## Move the result to the drawing thread and call installSvgMtsdfResource there.
  if pixelRange <= 0.0 or classify(pixelRange) in {fcNan, fcInf, fcNegInf}:
    raiseSvgMtsdfError("SVG MTSDF pixel range must be finite and positive")

  try:
    let parsed = parseSvgDocument(svgData)
    result.resource.size = parsed.viewportSize
    let dimensions = fieldDimensions(
      result.resource.size.x, result.resource.size.y, longEdge, minimumShortEdge
    )
    let usableWidth = dimensions.width.float64 - pixelRange
    let usableHeight = dimensions.height.float64 - pixelRange
    let documentScale = min(
      usableWidth / result.resource.size.x.float64,
      usableHeight / result.resource.size.y.float64,
    )
    let resourceName =
      if name.len > 0:
        "figdraw.svg:" & name
      else:
        "figdraw.svg:" & $hash(svgData) & ":" & $longEdge & ":" & $minimumShortEdge & ":" &
          $pixelRange & ":" & $adaptive & ":" & $renderMode
    let imageCount = max(2, parsed.elements.len * 2)
    var imageIndex = 0
    var index = 0
    while index < parsed.elements.len:
      let element = parsed.elements[index]
      var rasterStart = -1
      for groupIndex, group in element.compositeGroupStarts:
        if group.clipPathIds.len > 0 or group.maskIds.len > 0:
          rasterStart = groupIndex
          break
        result.resource.layers.add SvgLayer(
          kind: slkGroupStart, groupOpacity: group.opacity
        )
      let firstLayer = result.resource.layers.len
      if element.kind == sekText and rasterStart < 0:
        result.texts.add PreparedSvgText(beforeLayer: firstLayer, element: element)
        for closing in 0 ..< element.compositeGroupEnds:
          result.resource.layers.add SvgLayer(kind: slkGroupEnd)
        inc index
      elif rasterStart >= 0 or element.needsRaster():
        var last = index
        var keepEnds = 0
        if rasterStart >= 0:
          var depth = element.compositeGroupStarts.len - rasterStart
          while true:
            let closing = parsed.elements[last].compositeGroupEnds
            if closing >= depth:
              keepEnds = depth
              break
            depth -= closing
            inc last
            if last >= parsed.elements.len:
              raiseSvgMtsdfError("Unbalanced SVG compositing groups")
            depth += parsed.elements[last].compositeGroupStarts.len
        let skipStarts =
          if rasterStart >= 0: rasterStart else: element.compositeGroupStarts.len
        for rasterIndex in index .. last:
          if parsed.elements[rasterIndex].kind == sekText:
            raiseSvgMtsdfError(
              "SVG text inside a clip path or mask group is unsupported"
            )
        let raster = parsed.rasterizeRange(index, last, skipStarts, keepEnds, longEdge)
        result.images.add PreparedSvgImage(
          layer: firstLayer,
          name: layerName(resourceName, imageIndex, imageCount),
          pixels: raster.image,
          tintPixels: raster.tintImage,
        )
        result.resource.layers.add SvgLayer(
          kind: slkRasterGroup, rasterFrame: raster.frame
        )
        inc imageIndex
        result.resource.elementCount += last - index + 1
        for closing in keepEnds ..< parsed.elements[last].compositeGroupEnds:
          result.resource.layers.add SvgLayer(kind: slkGroupEnd)
        index = last + 1
      elif renderMode == srmRaster:
        let rasterScale =
          min(4096'f32, longEdge.float32) /
          max(result.resource.size.x, result.resource.size.y)
        if element.hasFill and element.fillPath.hasArea():
          let layer = rasterPathLayer(
            result, element.fillPath, element.fillRule, element.fillColor, resourceName,
            imageIndex, imageCount, rasterScale,
          )
          result.resource.layers.add layer
          inc imageIndex
        if element.hasStroke:
          let outline = strokeOutline(
            element.strokePath,
            element.sourceStrokeWidth,
            element.strokeCap.lineCap(),
            element.strokeJoin.lineJoin(),
            element.strokeMiterLimit,
            element.strokeDashArray,
            element.strokeDashOffset,
          )
          outline.transform(element.sourceTransform.matrix())
          if outline.hasArea():
            let layer = rasterPathLayer(
              result, outline, NonZero, element.strokeColor, resourceName, imageIndex,
              imageCount, rasterScale,
            )
            result.resource.layers.add layer
            inc imageIndex
        if result.resource.layers.len > firstLayer:
          inc result.resource.elementCount
        for closing in 0 ..< element.compositeGroupEnds:
          result.resource.layers.add SvgLayer(kind: slkGroupEnd)
        inc index
      else:
        let plainPrimitive =
          element.kind in {sekCircle, sekEllipse} and element.strokeDashArray.len == 0
        if plainPrimitive:
          if element.kind == sekCircle:
            result.resource.layers.add primitiveLayer(element, slkCircle)
          else:
            result.resource.layers.add primitiveLayer(element, slkEllipse)
        else:
          if element.hasFill and element.fillPath.hasArea():
            let squareRectangle =
              element.kind == sekRectangle and 'C' notin $element.strokePath
            if squareRectangle:
              result.resource.layers.add SvgLayer(
                kind: slkRectangle,
                paint: element.fillColor,
                transform: element.sourceTransform.toAffine(),
                primitiveBounds: element.strokePath.computeBounds(),
                drawsFill: true,
              )
            else:
              if documentScale <= 0:
                raiseSvgMtsdfError("SVG MTSDF dimensions must exceed the pixel range")
              let layer = newMtsdfLayer(
                result, element.fillPath, element.fillRule, element.fillColor,
                resourceName, imageIndex, imageCount, documentScale, pixelRange,
                adaptive,
              )
              result.resource.layers.add layer
              inc imageIndex
          if element.hasStroke:
            if element.nativeStroke():
              var segments: seq[SvgPathSegment]
              for segment in element.sourceStrokeSegments:
                segments.add segment.toSegment()
              result.resource.layers.add SvgLayer(
                kind: slkStrokePath,
                paint: element.strokeColor,
                transform: element.sourceTransform.toAffine(),
                segments: segments,
                strokeWidth: element.sourceStrokeWidth,
                strokeCap: element.strokeCap.toStrokeCap(),
                strokeJoin: element.strokeJoin.toStrokeJoin(),
                dashArray: element.strokeDashArray,
                dashOffset: element.strokeDashOffset,
                meshCache: SvgMeshCache(
                  sourcePath: element.strokePath,
                  sourceTransform: element.sourceTransform,
                  width: element.sourceStrokeWidth,
                  cap: element.strokeCap.lineCap(),
                  join: element.strokeJoin.lineJoin(),
                  miterLimit: element.strokeMiterLimit,
                  dashes: element.strokeDashArray,
                  dashOffset: element.strokeDashOffset,
                  key: layerName(resourceName, imageIndex, imageCount),
                  documentScale: documentScale,
                  requestedRange: pixelRange,
                  adaptive: adaptive,
                ),
              )
              inc imageIndex
            else:
              let outline = strokeOutline(
                element.strokePath,
                element.sourceStrokeWidth,
                element.strokeCap.lineCap(),
                element.strokeJoin.lineJoin(),
                element.strokeMiterLimit,
                element.strokeDashArray,
                element.strokeDashOffset,
              )
              if outline.hasArea():
                if element.strokeColor.a >= 1:
                  let ops = drawableStrokeOutlineOps(outline)
                  outline.transform(element.sourceTransform.matrix())
                  result.resource.layers.add SvgLayer(
                    kind: slkStrokeMesh,
                    paint: element.strokeColor,
                    transform: element.sourceTransform.toAffine(),
                    meshOps: ops,
                    meshStrokeWidth: element.strokeWidth,
                    meshCache: SvgMeshCache(
                      path: outline,
                      key: layerName(resourceName, imageIndex, imageCount),
                      documentScale: documentScale,
                      requestedRange: pixelRange,
                      adaptive: adaptive,
                    ),
                  )
                else:
                  outline.transform(element.sourceTransform.matrix())
                  if documentScale <= 0:
                    raiseSvgMtsdfError(
                      "SVG MTSDF dimensions must exceed the pixel range"
                    )
                  let layer = newMtsdfLayer(
                    result, outline, NonZero, element.strokeColor, resourceName,
                    imageIndex, imageCount, documentScale, pixelRange, adaptive,
                  )
                  result.resource.layers.add layer
                inc imageIndex
        if result.resource.layers.len > firstLayer:
          inc result.resource.elementCount
        for closing in 0 ..< element.compositeGroupEnds:
          result.resource.layers.add SvgLayer(kind: slkGroupEnd)
        inc index

    if result.resource.elementCount == 0 and result.texts.len == 0:
      raiseSvgMtsdfError("SVG contains no supported visible painted elements")
  except CatchableError as error:
    raiseSvgMtsdfError(error.msg)

proc installSvgMtsdfResource*(
    prepared: sink PreparedSvgMtsdfResource, resolveFont: SvgFontResolver = nil
): SvgMtsdfResource =
  ## Registers the pixels and resolves text fonts on the calling thread.
  try:
    result = move prepared.resource
    for image in prepared.images.mitems:
      let layer = addr result.layers[image.layer]
      if layer.kind == slkRasterGroup:
        layer.rasterImage = imageRef(imgId(image.name), move image.pixels)
        layer.tintImage = imageRef(imgId(image.name & ":tint"), move image.tintPixels)
      else:
        layer.image = imageRef(imgId(image.name), move image.pixels)

    if prepared.texts.len > 0:
      var
        layers = move result.layers
        nextLayer = 0
      for text in prepared.texts:
        while nextLayer < text.beforeLayer:
          result.layers.add move layers[nextLayer]
          inc nextLayer
        let first = result.layers.len
        result.addSvgText(text.element, resolveFont)
        if result.layers.len > first:
          inc result.elementCount
      while nextLayer < layers.len:
        result.layers.add move layers[nextLayer]
        inc nextLayer
    if result.elementCount == 0:
      raiseSvgMtsdfError("SVG contains no supported visible painted elements")
  except CatchableError as error:
    raiseSvgMtsdfError(error.msg)

proc newSvgMtsdfResource*(
    svgData: string,
    name = "",
    longEdge: Positive = DefaultSvgMtsdfLongEdge,
    minimumShortEdge: Positive = DefaultSvgMtsdfMinimumShortEdge,
    pixelRange = DefaultSvgMtsdfPixelRange,
    adaptive = true,
    renderMode = srmMtsdf,
    resolveFont: SvgFontResolver = nil,
): SvgMtsdfResource =
  ## Prepares SVG geometry, then creates the managed resources on this thread.
  ## Keep the returned resource alive while drawing it.
  prepareSvgMtsdfResource(
    svgData, name, longEdge, minimumShortEdge, pixelRange, adaptive, renderMode
  )
    .installSvgMtsdfResource(resolveFont)

proc newSvgMtsdfResourceFromFile*(
    filePath: string,
    name = "",
    longEdge: Positive = DefaultSvgMtsdfLongEdge,
    minimumShortEdge: Positive = DefaultSvgMtsdfMinimumShortEdge,
    pixelRange = DefaultSvgMtsdfPixelRange,
    adaptive = true,
    renderMode = srmMtsdf,
    resolveFont: SvgFontResolver = nil,
): SvgMtsdfResource =
  ## Reads an SVG file and creates its ordered vector and MTSDF layers.
  let data =
    try:
      readFile(filePath)
    except IOError as error:
      raiseSvgMtsdfError("Failed to read SVG: " & error.msg)
  newSvgMtsdfResource(
    data, name, longEdge, minimumShortEdge, pixelRange, adaptive, renderMode,
    resolveFont,
  )

proc len*(resource: SvgMtsdfResource): int =
  ## Returns the number of ordered layers, including opacity-group boundaries.
  resource.layers.len

proc image*(resource: SvgMtsdfResource): ImageRef =
  ## Returns the first MTSDF image, retained for single-image compatibility.
  for layer in resource.layers:
    if layer.kind in {slkMtsdfFill, slkMtsdfStroke}:
      return layer.image

proc pixelRange*(resource: SvgMtsdfResource): float32 =
  ## Returns the first MTSDF layer's pixel range, or zero for vector-only SVGs.
  for layer in resource.layers:
    if layer.kind in {slkMtsdfFill, slkMtsdfStroke}:
      return layer.pixelRange
