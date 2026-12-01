## Open PDF documents and draw their pages as reusable FigDraw layers.

import std/[atomics, math]
import pkg/opendocs/pdf/[cos, docmodel, gstate, source, types]

import ../fignodes
import ./pdfraster

export fignodes
export types.PdfError
export pdfraster.PdfFontResolver

const
  DefaultPdfPageLongEdge* = 1024
  MaxPdfPageLongEdge* = 4096

type
  PdfPageGeometry = object
    size: Vec2
    transform: Mat3
    resources: CosObj

  PdfDocument* = ref object
    ## An open PDF and its page metadata. Use it from one thread at a time.
    bytes: string
    parser: PdfDoc
    pages: seq[PdfPageGeometry]

  PdfPageResource* = object
    ## An ordered page resource. Retain it on its creating thread while drawing its nodes.
    content: PdfPageLayers
    size: Vec2
    pixelSize: IVec2

var nextPageImageId: Atomic[uint64]

proc inherited(doc: var PdfDoc, page: CosObj, key: string): CosObj =
  var node = page
  for depth in 0 .. doc.limits.maxWalkDepth:
    let value = node.dictGet(key)
    if value.kind != coNull:
      return doc.resolve(value)
    let parent = node.dictGet("Parent")
    if parent.kind == coNull:
      return CosObj(kind: coNull)
    node = doc.resolve(parent)
  raise newException(PdfError, "PDF page tree exceeds the nesting limit")

proc readBox(doc: var PdfDoc, value: CosObj): array[4, float32] =
  if value.kind != coArray or value.items.len != 4:
    raise newException(PdfError, "PDF page box must contain four numbers")
  for index, item in value.items:
    result[index] = finiteCoordinate(doc.resolve(item).asFloat())
  if result[0] > result[2]:
    swap(result[0], result[2])
  if result[1] > result[3]:
    swap(result[1], result[3])

proc pageGeometry(doc: var PdfDoc, page: CosObj): PdfPageGeometry =
  let media = doc.readBox(doc.inherited(page, "MediaBox"))
  let crop = doc.inherited(page, "CropBox")
  var (left, bottom, right, top) = (media[0], media[1], media[2], media[3])
  if crop.kind != coNull:
    let box = doc.readBox(crop)
    left = max(left, box[0])
    bottom = max(bottom, box[1])
    right = min(right, box[2])
    top = min(top, box[3])
  if right <= left or top <= bottom:
    raise newException(PdfError, "PDF page crop has no area")

  let rotate = doc.inherited(page, "Rotate")
  let angle =
    if rotate.kind == coNull:
      0
    else:
      ((rotate.asInt() mod 360) + 360) mod 360
  let matrix: Matrix =
    case angle
    of 0:
      [1.0, 0, 0, -1, -left.float64, top.float64]
    of 90:
      [0.0, 1, 1, 0, -bottom.float64, -left.float64]
    of 180:
      [-1.0, 0, 0, 1, right.float64, -bottom.float64]
    of 270:
      [0.0, -1, -1, 0, top.float64, right.float64]
    else:
      raise newException(PdfError, "PDF page rotation must be a multiple of 90")
  let unit = doc.resolve(page.dictGet("UserUnit"))
  let unitScale =
    if unit.kind == coNull:
      1'f32
    else:
      finiteCoordinate(unit.asFloat())
  if unitScale <= 0:
    raise newException(PdfError, "PDF page units must be positive")
  let w = finiteCoordinate((right.float64 - left.float64) * unitScale.float64)
  let h = finiteCoordinate((top.float64 - bottom.float64) * unitScale.float64)
  if w <= 0 or h <= 0:
    raise newException(PdfError, "PDF page size must be positive")
  result = PdfPageGeometry(
    size:
      if angle == 90 or angle == 270:
        vec2(h, w)
      else:
        vec2(w, h),
    transform: scale(vec2(unitScale)) * pdfMatrix(matrix),
    resources: doc.inherited(page, "Resources"),
  )

proc newPdfDocument*(data: sink string, password = ""): PdfDocument =
  ## Opens PDF bytes from memory and reads the page tree.
  if data.len == 0:
    raise newException(PdfError, "Empty PDF input")
  result = PdfDocument(bytes: data)
  # The parser borrows the document's own immutable buffer.
  let source = PdfSource(base: addr result.bytes[0], slen: result.bytes.len)
  result.parser = openDoc(source, password = password)
  for page in result.parser.pageDicts():
    result.pages.add result.parser.pageGeometry(page)
  if result.pages.len == 0:
    raise newException(PdfError, "PDF has no pages")

proc openPdfDocument*(filePath: string, password = ""): PdfDocument =
  ## Reads a PDF from disk. File-read failures are reported as PdfError.
  let data =
    try:
      readFile(filePath)
    except IOError as error:
      raise newException(PdfError, "Could not read PDF " & filePath & ": " & error.msg)
  newPdfDocument(data, password)

func pageCount*(doc: PdfDocument): int {.inline.} =
  if doc.isNil: 0 else: doc.pages.len

proc pageSize*(doc: PdfDocument, index: Natural): Vec2 =
  ## Returns the visible page's size in PDF points. Page indexes start at zero.
  if index >= doc.pageCount:
    raise newException(PdfError, "PDF page index is out of range: " & $index)
  doc.pages[index].size

func size*(page: PdfPageResource): Vec2 {.inline.} =
  ## Size of the displayed page in PDF points.
  page.size

func pixelSize*(page: PdfPageResource): IVec2 {.inline.} =
  ## Dimensions of the page's raster coordinate space in pixels.
  page.pixelSize

proc renderPdfPage*(
    doc: PdfDocument,
    index: Natural,
    longEdge: Positive = DefaultPdfPageLongEdge,
    resolveFont: PdfFontResolver = nil,
): PdfPageResource =
  ## Builds one page at the specified long edge in pixels.
  ## Graphics use cropped image layers and text uses FigDraw's glyph cache.
  ## The resource can outlive the document and be reused across frames.
  if longEdge > MaxPdfPageLongEdge:
    raise newException(PdfError, "PDF raster long edge exceeds " & $MaxPdfPageLongEdge)
  let size = doc.pageSize(index)
  let factor = longEdge.float64 / max(size.x, size.y).float64
  let width = max(1, round(size.x.float64 * factor).int)
  let height = max(1, round(size.y.float64 * factor).int)
  let geometry = doc.pages[index]
  let pixelsPerPoint = vec2(
    finiteCoordinate(width.float64 / size.x.float64),
    finiteCoordinate(height.float64 / size.y.float64),
  )
  let transform = scale(pixelsPerPoint) * geometry.transform
  let id = "figdraw.pdf:" & $nextPageImageId.fetchAdd(1'u64, moRelaxed)
  let content = rasterPdfPage(
    doc.parser, index, width, height, transform, geometry.resources, id, resolveFont
  )
  PdfPageResource(
    content: content, size: size, pixelSize: ivec2(width.int32, height.int32)
  )

func place(target: Rect, factor: Vec2, bounds: Rect): Rect =
  let pos = target.xy + bounds.xy * factor
  let size = bounds.wh * factor
  rect(pos.x, pos.y, size.x, size.y)

proc addPdfPage*(
    list: var RenderList, target: Rect, page: PdfPageResource, parent = (-1).FigIdx
): FigIdx {.discardable.} =
  ## Appends the page and its ordered layers at the supplied bounds.
  ## Returns the page root, which also clips its descendants to the paper.
  if page.pixelSize.x == 0 or target.w <= 0 or target.h <= 0:
    return (-1).FigIdx
  let pageBox = rect(0, 0, page.pixelSize.x.float32, page.pixelSize.y.float32)
  var nodeCount = 1
  for layer in page.content.layers:
    case layer.kind
    of plRaster:
      inc nodeCount
    of plText:
      nodeCount += (if layer.clip == pageBox: 2 else: 3)
  if list.nodes.len + nodeCount > high(int16).int + 1:
    raise newException(PdfError, "PDF page would exceed the render list's node limit")
  let paper = Fig(
    kind: nkRectangle,
    screenBox: target,
    fill: fill(rgba(255, 255, 255, 255)),
    flags: {NfRectMaskContent},
  )
  if parent.int < 0:
    result = list.addRoot(paper)
  else:
    result = list.addChild(parent, paper)
  let factor = target.wh / vec2(page.pixelSize.x.float32, page.pixelSize.y.float32)
  for layer in page.content.layers:
    case layer.kind
    of plRaster:
      list.addChild(
        result,
        Fig(
          kind: nkImage,
          screenBox: target.place(factor, layer.bounds),
          image: imageStyle(layer.image),
        ),
      )
    of plText:
      var clipParent = result
      if layer.clip != pageBox:
        clipParent = list.addChild(
          result,
          Fig(
            kind: nkTransform,
            screenBox: target.place(factor, layer.clip),
            flags: {NfRectMaskContent},
          ),
        )
      let transform = layer.transform
      var matrix = mat4()
      matrix[0, 0] = transform[0, 0] * factor.x
      matrix[0, 1] = transform[0, 1] * factor.y
      matrix[1, 0] = transform[1, 0] * factor.x
      matrix[1, 1] = transform[1, 1] * factor.y
      let position = target.xy + vec2(transform[2, 0], transform[2, 1]) * factor
      let textParent = list.addChild(
        clipParent,
        Fig(
          kind: nkTransform,
          screenBox: target,
          transform:
            TransformStyle(translation: position, matrix: matrix, useMatrix: true),
        ),
      )
      list.addChild(
        textParent, Fig(kind: nkText, screenBox: layer.bounds, textLayout: layer.layout)
      )
