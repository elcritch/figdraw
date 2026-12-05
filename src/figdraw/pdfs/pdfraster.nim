## Replay decoded PDF operators with FigDraw's Pixie rasterization dependency.

import std/[hashes, math, options, tables, unicode]
import pkg/pixie
import pkg/opendocs/pdf/[content, cos, docmodel, filters, gstate, images, text, types]

import ../common/fonttypes
from ../common/fontutils import typeset
from ../common/imgutils import ImageRef, imageRef, imgId
from ../common/filltypes import fill
from ../common/typefaces import
  FontRef, font, fontRef, fontId, getFigFont, loadTypeface, Ttf
from ../svgs/svgstrokes import strokeOutline

type
  PdfFontResolver* = proc(family: string, size: float32): FontRef {.closure.}
    ## Selects a FigDraw font for a PDF base font and its raster size in pixels.

  PdfLayerKind* = enum
    plRaster
    plText

  PdfLayer* = object
    bounds*: Rect
    case kind*: PdfLayerKind
    of plRaster:
      image*: ImageRef
    of plText:
      layout*: GlyphArrangement
      transform*: Mat3
      clip*: Rect

  PdfPageLayers* = object
    layers*: seq[PdfLayer]
    fonts: Table[FontId, FontRef]

  PaintState = object
    fillComponents, strokeComponents: int
    dashPhase: float32
    textClip: Rect
    complexClip: bool

  TextOrigin = object
    byteStart: int
    x: float64

  PageRaster = object
    ctx: Context
    pageTransform: Mat3
    resolveFont: PdfFontResolver
    fallbackFace: Option[TypefaceId]
    output: PdfPageLayers
    hasPendingPixels: bool
    imagePrefix: string
    opsLeft: int

proc finiteCoordinate*(value: float64): float32 =
  result = value.float32
  if classify(result) in {fcNan, fcInf, fcNegInf}:
    raise newException(PdfError, "PDF coordinates must be finite")

proc pdfMatrix*(value: Matrix): Mat3 =
  result = mat3()
  for index, n in value:
    result[index div 2, index mod 2] = finiteCoordinate(n)

proc checkedOperands(op: ContentOp, count: int): seq[CosObj] =
  if op.operands.len != count:
    raise newException(PdfError, "Wrong number of operands for PDF operator " & op.name)
  op.operands

proc number(value: CosObj): float32 =
  finiteCoordinate(value.asFloat())

proc point(args: openArray[CosObj], index = 0): Vec2 =
  vec2(args[index].number(), args[index + 1].number())

proc setColor(paint: Paint, args: openArray[CosObj], components: int) =
  if args.len != components:
    raise newException(PdfError, "Wrong number of PDF color components")
  let alpha = paint.color.a
  case components
  of 1:
    let gray = clamp(args[0].number(), 0, 1)
    paint.color = color(gray, gray, gray, alpha)
  of 3:
    paint.color = color(
      clamp(args[0].number(), 0, 1),
      clamp(args[1].number(), 0, 1),
      clamp(args[2].number(), 0, 1),
      alpha,
    )
  of 4:
    let black = 1 - clamp(args[3].number(), 0, 1)
    paint.color = color(
      (1 - clamp(args[0].number(), 0, 1)) * black,
      (1 - clamp(args[1].number(), 0, 1)) * black,
      (1 - clamp(args[2].number(), 0, 1)) * black,
      alpha,
    )
  else:
    raise newException(PdfError, "Unsupported PDF color space")

proc resource(doc: var PdfDoc, resources: CosObj, category, name: string): CosObj =
  let entries = doc.resolve(resources.dictGet(category))
  doc.resolve(entries.dictGet(name))

proc colorComponents(doc: var PdfDoc, resources: CosObj, name: string): int =
  case name
  of "DeviceGray":
    1
  of "DeviceRGB":
    3
  of "DeviceCMYK":
    4
  else:
    let space = doc.resource(resources, "ColorSpace", name)
    if space.kind == coNull:
      raise newException(PdfError, "Unsupported PDF color space /" & name)
    let parsed = doc.parseColorSpace(space)
    if parsed.kind notin {ckDeviceGray, ckDeviceRGB, ckDeviceCMYK, ckICCBased}:
      raise newException(PdfError, "Unsupported PDF paint color space /" & name)
    ncompOf(parsed)

proc stroke(ctx: Context, path: Path, transform: Mat3, dashPhase: float32) =
  if ctx.lineWidth == 0:
    ctx.lineWidth = 1
    defer:
      ctx.lineWidth = 0
    ctx.stroke(path)
  elif abs(transform.determinant()) > 0:
    let localPath = path.copy()
    localPath.transform(transform.inverse())
    let dashes = ctx.getLineDash()
    if dashes.len > 0:
      let outline = strokeOutline(
        localPath, ctx.lineWidth, ctx.lineCap, ctx.lineJoin, ctx.miterLimit, dashes,
        dashPhase,
      )
      let saved = ctx.fillStyle
      ctx.fillStyle = ctx.strokeStyle
      ctx.setTransform(transform)
      defer:
        ctx.fillStyle = saved
        ctx.resetTransform()
      ctx.fill(outline)
    else:
      ctx.setTransform(transform)
      defer:
        ctx.resetTransform()
      ctx.stroke(localPath)

proc lineSettings(ctx: Context, state: var PaintState, op: ContentOp) =
  if op.name == "d":
    let args = op.checkedOperands(2)
    if args[0].kind != coArray:
      raise newException(PdfError, "PDF dash pattern must be an array")
    var pattern: seq[float32]
    var period = 0'f32
    for entry in args[0].items:
      let length = entry.number()
      if length < 0:
        raise newException(PdfError, "PDF dash lengths must be nonnegative")
      period += length
      pattern.add length
    if pattern.len > 0 and period == 0:
      raise newException(PdfError, "PDF dash lengths cannot all be zero")
    ctx.setLineDash(pattern)
    state.dashPhase = args[1].number()
  else:
    let value = op.checkedOperands(1)[0].number()
    case op.name
    of "w":
      if value < 0:
        raise newException(PdfError, "PDF line width must be nonnegative")
      ctx.lineWidth = value
    of "M":
      ctx.miterLimit = max(1, value)
    of "J":
      case value
      of 0:
        ctx.lineCap = ButtCap
      of 1:
        ctx.lineCap = RoundCap
      of 2:
        ctx.lineCap = SquareCap
      else:
        raise newException(PdfError, "Invalid PDF line cap")
    of "j":
      case value
      of 0:
        ctx.lineJoin = MiterJoin
      of 1:
        ctx.lineJoin = RoundJoin
      of 2:
        ctx.lineJoin = BevelJoin
      else:
        raise newException(PdfError, "Invalid PDF line join")
    else:
      discard

proc externalState(
    doc: var PdfDoc,
    resources: CosObj,
    name: string,
    ctx: Context,
    state: var PaintState,
) =
  let settings = doc.resource(resources, "ExtGState", name)
  if settings.kind != coDict:
    raise newException(PdfError, "Missing PDF graphics state /" & name)
  for (op, key) in [("w", "LW"), ("J", "LC"), ("j", "LJ"), ("M", "ML")]:
    let value = settings.dictGet(key)
    if value.kind != coNull:
      ctx.lineSettings(state, ContentOp(name: op, operands: @[value]))
  let dashes = settings.dictGet("D")
  if dashes.kind == coArray:
    ctx.lineSettings(state, ContentOp(name: "d", operands: dashes.items))
  let fillAlpha = settings.dictGet("ca")
  let strokeAlpha = settings.dictGet("CA")
  if fillAlpha.kind != coNull:
    ctx.fillStyle.color.a = clamp(fillAlpha.number(), 0, 1)
  if strokeAlpha.kind != coNull:
    ctx.strokeStyle.color.a = clamp(strokeAlpha.number(), 0, 1)
  let blend = settings.dictGet("BM")
  if blend.kind != coNull and (blend.kind != coName or blend.name != "Normal"):
    raise newException(PdfError, "Unsupported PDF blend mode")
  let mask = settings.dictGet("SMask")
  if mask.kind != coNull and (mask.kind != coName or mask.name != "None"):
    raise newException(PdfError, "Unsupported PDF graphics-state soft mask")

proc embeddedFace(
    doc: var PdfDoc, definition: CosObj, name: string
): Option[TypefaceId] =
  var face = definition
  let descendants = doc.resolve(face.dictGet("DescendantFonts"))
  if descendants.kind == coArray and descendants.items.len > 0:
    face = doc.resolve(descendants.items[0])
  let descriptor = doc.resolve(face.dictGet("FontDescriptor"))
  let data = doc.resolve(descriptor.dictGet("FontFile2"))
  if data.kind == coStream:
    try:
      result = some(loadTypeface(name, decodeCosStream(data, doc.limits), Ttf))
    except PixieError:
      discard # Some embedded PDF subsets lack the tables Pixie needs.

proc flushPixels(page: var PageRaster) =
  if page.hasPendingPixels:
    let bounds = page.ctx.image.opaqueBounds()
    if bounds.w > 0 and bounds.h > 0:
      let id = imgId(page.imagePrefix & ":" & $page.output.layers.len)
      let image = imageRef(id, page.ctx.image.subImage(bounds))
      page.output.layers.add PdfLayer(kind: plRaster, bounds: bounds, image: image)
    page.ctx.image.fill(color(0, 0, 0, 0))
    page.hasPendingPixels = false

proc textOrigins(
    gs: var GState, decoder: FontDecoder, codes, decoded: string, usePdfWidths: bool
): seq[TextOrigin] =
  ## Each decoded byte inherits the origin of its PDF character code.
  let horizontalScale = gs.text.scale / 100
  let charSpace = gs.text.charSpace * horizontalScale
  let wordSpace = gs.text.wordSpace * horizontalScale
  let widthScale = gs.text.fontSize * horizontalScale / 1000
  result = newSeq[TextOrigin](decoded.len)
  var codeStart, byteStart: int
  var spacing, advance: float64
  while codeStart < codes.len:
    var codeLen = decoder.codeLen
    if decoder.composite and decoder.codes.len != 0:
      # Use the same longest codespace match as OpenDocs.
      var code = 0
      codeLen = 0
      for width in 1 .. min(4, codes.len - codeStart):
        code = code * 256 + ord(codes[codeStart + width - 1])
        for space in decoder.codes:
          if space.len == width and code >= space.lo and code <= space.hi:
            codeLen = width
            break
    if codeLen <= 0 or codeLen > codes.len - codeStart:
      raise newException(PdfError, "Invalid PDF text code length")
    var code = 0
    for index in codeStart ..< codeStart + codeLen:
      code = code * 256 + ord(codes[index])
    let byteCount =
      if decoder.hasCMap and code in decoder.cmap.entries:
        decoder.cmap.entries[code].len
      elif byteStart < decoded.len:
        decoded.runeLenAt(byteStart)
      else:
        raise newException(PdfError, "Incomplete decoded PDF text")
    if byteCount > decoded.len - byteStart:
      raise newException(PdfError, "Invalid decoded PDF text length")
    for index in byteStart ..< byteStart + byteCount:
      result[index] = TextOrigin(byteStart: byteStart, x: advance + spacing)
    if usePdfWidths:
      advance += decoder.widths.getOrDefault(code, decoder.missingWidth) * widthScale
    spacing += charSpace
    if codeLen == 1 and code == 0x20:
      spacing += wordSpace
    codeStart += codeLen
    byteStart += byteCount
  if byteStart != decoded.len:
    raise newException(PdfError, "Unexpected bytes in decoded PDF text")
  gs.textMatrix = concatMatrix([1.0, 0, 0, 1, spacing, 0], gs.textMatrix)

proc positionGlyphs(
    layout: var GlyphArrangement,
    origins: seq[TextOrigin],
    scale: float64,
    usePdfWidths: bool,
) =
  var left, right: float32
  var contentHash = layout.contentHash
  var shapedOrigins: Table[int, float32]
  for index, glyph in layout.edit().arrangedGlyphs.mpairs:
    let sourceByte = glyph.source.byteStart.uint64
    if sourceByte >= origins.len.uint64:
      raise newException(PdfError, "PDF glyph source is outside the decoded text")
    let origin = origins[sourceByte.int]
    var shift = finiteCoordinate(origin.x / scale)
    if usePdfWidths:
      # Use the shaped pen position so the glyph offset and any further glyphs
      # produced by this code keep their positions relative to its origin.
      shift -= shapedOrigins.mgetOrPut(origin.byteStart, glyph.pos.x - glyph.offset.x)
    if shift != 0:
      glyph.pos.x += shift
      glyph.rect.x += shift
      layout.edit().positions[index].x += shift
      layout.edit().selectionRects[index].x += shift
      contentHash = contentHash !& hash(shift)
    left = min(left, glyph.rect.x)
    right = max(right, glyph.rect.x + glyph.rect.w)
  layout.edit().bounding.x = left
  layout.edit().bounding.w = right - left
  if contentHash != layout.contentHash:
    layout.contentHash = !$contentHash

proc showText(
    page: var PageRaster,
    doc: var PdfDoc,
    resources: CosObj,
    gs: var GState,
    decoders: var Table[string, FontDecoder],
    faces: var Table[string, Option[TypefaceId]],
    chars: CosObj,
    state: PaintState,
) =
  if chars.kind != coStr:
    raise newException(PdfError, "PDF text-show operator needs a string")
  let start = gs.textMatrix
  let charSpace = gs.text.charSpace
  let wordSpace = gs.text.wordSpace
  gs.text.charSpace = 0
  gs.text.wordSpace = 0
  let run = doc.showTextRun(WalkedOp(resources: resources), gs, decoders, chars.sval)
  gs.text.charSpace = charSpace
  gs.text.wordSpace = wordSpace
  let unspacedEnd = gs.textMatrix
  var origins: seq[TextOrigin]
  var usePdfWidths = false
  if run.isSome:
    if run.get().vert:
      if charSpace != 0 or wordSpace != 0:
        gs.textMatrix = start
        discard
          doc.showTextRun(WalkedOp(resources: resources), gs, decoders, chars.sval)
    else:
      # OpenDocs keys decoder entries by WalkedOp depth and resource name.
      let decoder = addr decoders["0/" & gs.text.fontName]
      # For simple fonts without metrics, OpenDocs uses a generic 500-unit
      # advance. Keep the existing fallback layout when no PDF widths are known.
      usePdfWidths =
        decoder.widths.len > 0 or decoder.composite or decoder.missingWidth != 500
      if usePdfWidths or charSpace != 0 or wordSpace != 0:
        origins = gs.textOrigins(decoder[], chars.sval, run.get().text, usePdfWidths)
  let mode = gs.text.renderMode
  let color = page.ctx.fillStyle.color
  if run.isNone or mode == 3 or state.textClip.w <= 0 or state.textClip.h <= 0:
    return
  if mode != 0 or run.get().vert or state.complexClip:
    raise
      newException(PdfError, "PDF text requires horizontal fill and a rectangular clip")
  if color.a == 0:
    return

  let name = gs.text.fontName
  let definition = doc.resource(resources, "Font", name)
  let base = definition.dictGet("BaseFont")
  let family = if base.kind == coName: base.name else: name
  let frame = page.pageTransform * pdfMatrix(concatMatrix(start, gs.ctm))
  let pixelsPerUnit = length(vec2(frame[1, 0], frame[1, 1]))
  if pixelsPerUnit <= 0 or gs.text.fontSize == 0 or gs.text.scale == 0:
    return
  let size =
    clamp(finiteCoordinate(abs(gs.text.fontSize) * pixelsPerUnit.float64), 1, 256)
  var font: FontRef
  if not page.resolveFont.isNil:
    font = page.resolveFont(family, size)
  if font.isNil:
    if name notin faces:
      faces[name] = doc.embeddedFace(definition, family)
    if faces[name].isSome:
      font = fontRef(faces[name].get(), size)
    else:
      if page.fallbackFace.isNone:
        page.fallbackFace = some(loadTypeface("Ubuntu.ttf"))
      font = fontRef(page.fallbackFace.get(), size)
  let fontValue = font.font
  if fontValue.size <= 0:
    raise newException(PdfError, "PDF font resolver returned a nonpositive size")
  let style = fs(fontValue, fill(color.rgba))
  var layout = typeset(
    rect(0, 0, 0, 0), [(style, run.get().text)], minContent = true, wrap = false
  )
  if layout.arrangedGlyphs.len == 0:
    return
  page.output.fonts[font.fontId] = font
  for fontIndex in 0 ..< layout.fonts.len:
    let glyphFont = layout.fonts[fontIndex]
    if glyphFont.fontId notin page.output.fonts:
      page.output.fonts[glyphFont.fontId] = fontRef(getFigFont(glyphFont.fontId))

  let bounds = layout.layoutContentSize()
  let baseline = start[0] * start[0] + start[1] * start[1]
  let fontScale = gs.text.fontSize / fontValue.size.float64
  var horizontal = fontScale * gs.text.scale / 100
  if not usePdfWidths and bounds.x > 0 and baseline > 0:
    let dx = unspacedEnd[4] - start[4]
    let dy = unspacedEnd[5] - start[5]
    let advance = (dx * start[0] + dy * start[1]) / baseline
    if advance != 0:
      horizontal = advance / bounds.x.float64
  if origins.len > 0:
    layout.positionGlyphs(origins, horizontal, usePdfWidths)
  let spacedBounds = layout.layoutContentSize()
  let first = layout.arrangedGlyphs[0]
  let transform =
    frame * translate(vec2(0, finiteCoordinate(gs.text.rise))) *
    scale(vec2(finiteCoordinate(horizontal), finiteCoordinate(-fontScale))) *
    translate(vec2(0, -first.pos.y + first.offset.y))
  page.flushPixels()
  page.output.layers.add PdfLayer(
    kind: plText,
    bounds: rect(0, 0, spacedBounds.x, layout.bounding.h),
    layout: layout,
    transform: transform,
    clip: state.textClip,
  )

proc applyJpegDecode(image: Image, raw: PdfRawImage) =
  if raw.isMask or raw.cs.kind notin {ckDeviceGray, ckDeviceRGB}:
    return
  var channels: array[3, array[256, uint8]]
  var identity = true
  for index, (lo, hi) in raw.decode:
    if classify(lo) in {fcNan, fcInf, fcNegInf} or
        classify(hi) in {fcNan, fcInf, fcNegInf}:
      raise newException(PdfError, "PDF image decode values must be finite")
    if (lo, hi) != (0.0, 1.0):
      identity = false
    for sample in 0 .. 255:
      let fraction = sample.float64 / 255
      let value = (1 - fraction) * lo + fraction * hi
      channels[index][sample] = uint8(round(clamp(value, 0, 1) * 255))
  if identity:
    return
  if raw.cs.kind == ckDeviceGray:
    for pixel in image.data.mitems:
      let gray = channels[0][pixel.r]
      pixel = rgbx(gray, gray, gray, pixel.a)
  else:
    for pixel in image.data.mitems:
      pixel =
        rgbx(channels[0][pixel.r], channels[1][pixel.g], channels[2][pixel.b], pixel.a)

proc paintImage(
    page: var PageRaster, raw: PdfRawImage, transform: Mat3, maxPixels: int
) =
  if raw.width <= 0 or raw.height <= 0 or raw.width > maxPixels div raw.height:
    raise newException(PdfError, "Invalid PDF image dimensions")
  if raw.mask.kind != coNull or raw.smask.kind != coNull:
    raise newException(PdfError, "Unsupported PDF image mask")
  let tint = page.ctx.fillStyle.color
  let image =
    if raw.coded and raw.coding == "dct":
      let jpeg = decodeImage(raw.samples)
      if jpeg.width != raw.width or jpeg.height != raw.height:
        raise newException(PdfError, "PDF image dimensions differ from its JPEG stream")
      jpeg.applyJpegDecode(raw)
      jpeg
    elif raw.coded:
      raise newException(PdfError, "Unsupported PDF image encoding")
    else:
      let image = newImage(raw.width, raw.height)
      let bytes = unpackSamples(
        raw.samples, raw.width, raw.height, raw.bpc, raw.ncomp, raw.decode
      )
      if raw.isMask:
        for index in 0 ..< image.data.len:
          var color = tint
          color.a = (255 - bytes[index].uint8).float32 / 255
          image.data[index] = color.rgba.rgbx
      elif raw.cs.kind == ckDeviceGray:
        for index in 0 ..< image.data.len:
          let value = bytes[index].uint8
          image.data[index] = rgbx(value, value, value, 255)
      elif raw.cs.kind == ckDeviceRGB:
        for index in 0 ..< image.data.len:
          let offset = index * 3
          image.data[index] = rgbx(
            bytes[offset].uint8, bytes[offset + 1].uint8, bytes[offset + 2].uint8, 255
          )
      else:
        raise newException(PdfError, "Unsupported PDF image color space")
      image
  # Apply opacity before drawing so Pixie applies the clip coverage only once.
  let opacity = round(tint.a * 255).uint8
  if opacity != 255:
    for pixel in image.data.mitems:
      pixel = pixel * opacity
  page.ctx.setTransform(transform * translate(vec2(0, 1)) * scale(vec2(1, -1)))
  defer:
    page.ctx.resetTransform()
  page.ctx.drawImage(image, 0, 0, 1, 1)
  page.hasPendingPixels = true

proc mappedRect(origin, size: Vec2, transform: Mat3): Option[Rect] =
  let axisAligned =
    (transform[0, 1] == 0 and transform[1, 0] == 0) or
    (transform[0, 0] == 0 and transform[1, 1] == 0)
  if axisAligned:
    let a = transform * origin
    let b = transform * (origin + size)
    let pos = min(a, b)
    let wh = max(a, b) - pos
    result = some(rect(pos.x, pos.y, wh.x, wh.y))

proc rectangleBounds(points: array[5, Vec2], count: int): Option[Rect] =
  if count == 4 or (count == 5 and points[0] == points[4]):
    let (a, b, c, d) = (points[0], points[1], points[2], points[3])
    if (a.x == b.x and b.y == c.y and c.x == d.x and d.y == a.y) or
        (a.y == b.y and b.x == c.x and c.y == d.y and d.x == a.x):
      let pos = min(a, c)
      let size = max(a, c) - pos
      result = some(rect(pos.x, pos.y, size.x, size.y))

proc clipText(state: var PaintState, bounds: Option[Rect]) =
  if bounds.isNone:
    state.complexClip = true
  else:
    let a = state.textClip
    let b = bounds.get()
    let x = max(a.x, b.x)
    let y = max(a.y, b.y)
    let w = min(a.x + a.w, b.x + b.w) - x
    let h = min(a.y + a.h, b.y + b.h) - y
    state.textClip = rect(x, y, max(w, 0), max(h, 0))

proc renderOps(
    page: var PageRaster,
    doc: var PdfDoc,
    resources: CosObj,
    ops: seq[ContentOp],
    gs: var GState,
    inheritedPaint: PaintState,
    depth: int,
) =
  let ctx = page.ctx
  var
    path = newPath()
    hasPath = false
    pathBounds: Option[Rect]
    pathPoints: array[5, Vec2]
    pointCount = 0
    clipPath = false
    clipRule = NonZero
    current, subpath: Vec2
    paint = inheritedPaint
    saved: seq[PaintState]
    decoders: Table[string, FontDecoder]
    faces: Table[string, Option[TypefaceId]]
  defer:
    for state in saved:
      ctx.restore()

  for op in ops:
    dec page.opsLeft
    if page.opsLeft < 0:
      raise newException(PdfError, "PDF page exceeds the operator limit")
    let transform = page.pageTransform * pdfMatrix(gs.ctm)
    case op.name
    of "q":
      if saved.len >= doc.limits.maxWalkDepth:
        raise
          newException(PdfError, "PDF graphics-state stack exceeds the nesting limit")
      saved.add(paint)
      ctx.save()
      gs.applyOp(op)
    of "Q":
      if saved.len > 0:
        paint = saved.pop()
        ctx.restore()
        gs.applyOp(op)
    of "w", "J", "j", "M", "d":
      ctx.lineSettings(paint, op)
    of "g", "rg", "k":
      paint.fillComponents =
        if op.name == "g":
          1
        elif op.name == "rg":
          3
        else:
          4
      ctx.fillStyle.setColor(op.operands, paint.fillComponents)
    of "G", "RG", "K":
      paint.strokeComponents =
        if op.name == "G":
          1
        elif op.name == "RG":
          3
        else:
          4
      ctx.strokeStyle.setColor(op.operands, paint.strokeComponents)
    of "cs":
      paint.fillComponents =
        doc.colorComponents(resources, op.checkedOperands(1)[0].asName())
      ctx.fillStyle.color = color(0, 0, 0, ctx.fillStyle.color.a)
    of "CS":
      paint.strokeComponents =
        doc.colorComponents(resources, op.checkedOperands(1)[0].asName())
      ctx.strokeStyle.color = color(0, 0, 0, ctx.strokeStyle.color.a)
    of "sc", "scn":
      ctx.fillStyle.setColor(op.operands, paint.fillComponents)
    of "SC", "SCN":
      ctx.strokeStyle.setColor(op.operands, paint.strokeComponents)
    of "gs":
      doc.externalState(resources, op.checkedOperands(1)[0].asName(), ctx, paint)
    of "m":
      pathBounds = none(Rect)
      current = transform * op.checkedOperands(2).point()
      pointCount = if hasPath: 0 else: 1
      pathPoints[0] = current
      hasPath = true
      subpath = current
      path.moveTo(current)
    of "l":
      hasPath = true
      pathBounds = none(Rect)
      current = transform * op.checkedOperands(2).point()
      if pointCount > 0 and pointCount < pathPoints.len:
        pathPoints[pointCount] = current
        inc pointCount
      else:
        pointCount = 0
      path.lineTo(current)
    of "c":
      hasPath = true
      pathBounds = none(Rect)
      pointCount = 0
      let args = op.checkedOperands(6)
      current = transform * args.point(4)
      path.bezierCurveTo(transform * args.point(), transform * args.point(2), current)
    of "v":
      hasPath = true
      pathBounds = none(Rect)
      pointCount = 0
      let args = op.checkedOperands(4)
      let last = current
      current = transform * args.point(2)
      path.bezierCurveTo(last, transform * args.point(), current)
    of "y":
      hasPath = true
      pathBounds = none(Rect)
      pointCount = 0
      let args = op.checkedOperands(4)
      current = transform * args.point(2)
      path.bezierCurveTo(transform * args.point(), current, current)
    of "h":
      if pointCount > 0:
        pathBounds = rectangleBounds(pathPoints, pointCount)
        pointCount = 0
      path.closePath()
      current = subpath
    of "re":
      let args = op.checkedOperands(4)
      let origin = args.point()
      let size = args.point(2)
      pathBounds =
        if not hasPath:
          mappedRect(origin, size, transform)
        else:
          none(Rect)
      pointCount = 0
      hasPath = true
      subpath = transform * origin
      current = subpath
      path.moveTo(subpath)
      path.lineTo(transform * (origin + vec2(size.x, 0)))
      path.lineTo(transform * (origin + size))
      path.lineTo(transform * (origin + vec2(0, size.y)))
      path.closePath()
    of "W", "W*":
      clipPath = true
      clipRule = if op.name == "W*": EvenOdd else: NonZero
    of "S", "s", "f", "F", "f*", "B", "B*", "b", "b*", "n":
      if op.name in ["s", "b", "b*"]:
        path.closePath()
      if op.name in ["f", "F", "f*", "B", "B*", "b", "b*"]:
        ctx.fill(path, if op.name[^1] == '*': EvenOdd else: NonZero)
        page.hasPendingPixels = true
      if op.name in ["S", "s", "B", "B*", "b", "b*"]:
        ctx.stroke(path, transform, paint.dashPhase)
        page.hasPendingPixels = true
      if clipPath:
        ctx.clip(path, clipRule)
        let bounds =
          if pointCount > 0:
            rectangleBounds(pathPoints, pointCount)
          else:
            pathBounds
        paint.clipText(bounds)
        clipPath = false
      path = newPath()
      hasPath = false
      pathBounds = none(Rect)
      pointCount = 0
    of "Tj", "'", "\"":
      let args = op.checkedOperands(if op.name == "\"": 3 else: 1)
      if op.name == "\"":
        gs.text.wordSpace = args[0].asFloat()
        gs.text.charSpace = args[1].asFloat()
      if op.name != "Tj":
        gs.applyOp(ContentOp(name: "T*"))
      page.showText(doc, resources, gs, decoders, faces, args[^1], paint)
    of "TJ":
      let args = op.checkedOperands(1)[0]
      if args.kind != coArray:
        raise newException(PdfError, "PDF TJ operator needs an array")
      for item in args.items:
        if item.kind == coStr:
          page.showText(doc, resources, gs, decoders, faces, item, paint)
        else:
          let offset = -item.asFloat() * gs.text.fontSize * gs.text.scale / 100_000
          gs.textMatrix = concatMatrix([1.0, 0, 0, 1, offset, 0], gs.textMatrix)
    of "BI":
      let image = doc.inlineRawImage(WalkedOp(op: op, resources: resources), 0)
      page.paintImage(image, transform, doc.limits.maxImagePixels)
    of "Do":
      let name = op.checkedOperands(1)[0].asName()
      let obj = doc.lookupXObject(resources, name)
      case obj.dictGet("Subtype").asName()
      of "Image":
        let image = doc.parseRawImage(name, obj)
        page.paintImage(image, transform, doc.limits.maxImagePixels)
      of "Form":
        if depth >= doc.limits.maxNestedXObject or obj.kind != coStream:
          raise
            newException(PdfError, "Invalid or excessively nested PDF form /" & name)
        var child = initGState()
        child.ctm = gs.ctm
        child.text = gs.text
        let matrix = doc.resolve(obj.dictGet("Matrix"))
        if matrix.kind == coArray:
          child.applyOp(ContentOp(name: "cm", operands: matrix.items))
        elif matrix.kind != coNull:
          raise newException(PdfError, "PDF form /" & name & " has an invalid matrix")
        let box = doc.resolve(obj.dictGet("BBox"))
        if box.kind != coArray or box.items.len != 4:
          raise newException(PdfError, "PDF form /" & name & " needs a bounding box")
        let bounds = newPath()
        let pos = box.items.point()
        let size = box.items.point(2) - pos
        bounds.rect(pos.x, pos.y, size.x, size.y)
        let frameTransform = page.pageTransform * pdfMatrix(child.ctm)
        bounds.transform(frameTransform)
        var childPaint = paint
        childPaint.clipText(mappedRect(pos, size, frameTransform))
        let own = doc.resolve(obj.dictGet("Resources"))
        let frame = if own.kind == coDict: own else: resources
        let commands = parseContentStream(decodeCosStream(obj, doc.limits), doc.limits)
        ctx.save()
        try:
          ctx.clip(bounds)
          page.renderOps(doc, frame, commands, child, childPaint, depth + 1)
        finally:
          ctx.restore()
      else:
        raise newException(PdfError, "Unsupported PDF XObject /" & name)
    of "cm", "BT", "ET", "Tm", "Td", "TD", "T*", "Tf", "Tc", "Tw", "Tz", "TL", "Tr",
        "Ts":
      gs.applyOp(op)
    of "ri", "i", "MP", "DP", "BMC", "BDC", "EMC", "BX", "EX":
      discard
    else:
      raise newException(PdfError, "Unsupported PDF drawing operator " & op.name)

proc rasterPdfPage*(
    doc: var PdfDoc,
    index, width, height: int,
    transform: Mat3,
    resources: CosObj,
    imagePrefix: string,
    resolveFont: PdfFontResolver,
): PdfPageLayers =
  try:
    let ctx = newContext(width, height)
    var page = PageRaster(
      ctx: ctx,
      pageTransform: transform,
      opsLeft: doc.limits.maxContentOps,
      imagePrefix: imagePrefix,
      resolveFont: resolveFont,
    )
    var gs = initGState()
    let ops = doc.walkPageOps(index)
    let paint = PaintState(
      fillComponents: 1,
      strokeComponents: 1,
      textClip: rect(0, 0, width.float32, height.float32),
    )
    page.renderOps(doc, resources, ops, gs, paint, 0)
    page.flushPixels()
    result = page.output
  except PixieError as error:
    raise newException(PdfError, "Could not rasterize PDF page: " & error.msg)
