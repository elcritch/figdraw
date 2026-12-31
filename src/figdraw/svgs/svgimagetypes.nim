## SVG paint resource declarations shared by clients and the renderer.

import std/tables

from pkg/pixie/paths import Path, LineCap, LineJoin
from ../common/fontrefs import FontRef
from ../fignodes import
  Color, DrawableOp, FontId, GlyphArrangement, ImageRef, Rect, Vec2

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

  SvgCoverageCache* = object
    scale: float32
    image: ImageRef
    frame: Rect

  SvgMeshCache* = ref object
    path: Path
    sourcePath: Path
    sourceTransform: SvgAffineTransform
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
