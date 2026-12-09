import std/[math, unittest]
from figdraw/common/fonttypes import arrangedGlyphs
from figdraw/common/typefaces import FontRef, fontRef, hasFont, loadTypeface
import figdraw/svgs/svg

const mixedSvg = """
<svg viewBox="0 0 80 40">
  <g fill="#cc7226" stroke="#102030" stroke-width="2">
    <path d="M4 4 H36 V26 H4 Z" fill-opacity="0.5"/>
  </g>
  <circle cx="56" cy="20" r="8" fill="red" stroke="blue"/>
  <ellipse cx="70" cy="20" rx="6" ry="10" fill="green" stroke="black"/>
</svg>
"""

proc prepareMixedSvg(destination: ptr PreparedSvgMtsdfResource) {.thread.} =
  destination[] = prepareSvgMtsdfResource(mixedSvg)

suite "SVG drawing layers":
  test "installs SVG layers prepared on another thread":
    var prepared: PreparedSvgMtsdfResource
    var worker: Thread[ptr PreparedSvgMtsdfResource]
    createThread(worker, prepareMixedSvg, addr prepared)
    joinThread(worker)
    let svg = installSvgMtsdfResource(move prepared)
    check svg.elementCount == 3
    check svg.layers[0].kind == slkMtsdfFill
    check not svg.layers[0].image.isNil

  test "shapes SVG text and preserves its baseline, width and paint order":
    let markup = """
<svg viewBox="0 0 160 60">
  <rect x="0" y="0" width="160" height="60" fill="white"/>
  <g transform="translate(5 4)" font-family="Ubuntu" font-size="16px" fill="red">
    <text x="80" y="32" text-anchor="middle" textLength="60">A &amp; B</text>
  </g>
  <rect x="150" y="0" width="10" height="10" fill="blue"/>
</svg>
"""
    expect SvgMtsdfError:
      discard newSvgMtsdfResource(markup)
    let typeface = loadTypeface("Ubuntu.ttf")
    let svg = newSvgMtsdfResource(
      markup,
      resolveFont = proc(family: string, size: float32): FontRef =
        check family == "Ubuntu"
        check size == 16
        fontRef(typeface, size),
    )
    require svg.layers.len == 3
    check svg.layers[0].kind == slkRectangle
    require svg.layers[1].kind == slkText
    check svg.layers[2].kind == slkRectangle
    let layer = svg.layers[1]
    check layer.textBounds.w == 60
    check layer.transform.tx == 55
    check abs(layer.transform.ty + layer.textLayout.arrangedGlyphs[0].pos.y - 36) < 0.001
    check layer.textLayout.arrangedGlyphs.len == 5
    check layer.textLayout.arrangedGlyphs[2].rune.int == ord('&')
    check hasFont(layer.textLayout.fonts[0].fontId)

    var list: RenderList
    let tint = fill(rgba(0, 100, 255, 255))
    discard list.addSvgMtsdf(rect(0, 0, 160, 60), svg, tint)
    require list.nodes.len == 6
    require list.nodes[3].kind == nkText
    check list.nodes[3].textLayout.spanColors[0] == tint
    check layer.textLayout.spanColors[0] == fill(rgba(255, 0, 0, 255))

  test "uses one line of height for single-word and multi-word text":
    let typeface = loadTypeface("Ubuntu.ttf")
    let svg = newSvgMtsdfResource(
      """
<svg viewBox="0 0 160 60" font-family="Ubuntu" font-size="16">
  <text x="10" y="20">ABC</text>
  <text x="10" y="40">AB CD EF GH</text>
</svg>
""",
      resolveFont = proc(family: string, size: float32): FontRef =
        fontRef(typeface, size),
    )
    var list: RenderList
    discard list.addSvgMtsdf(rect(0, 0, 160, 60), svg)
    var textBoxes: seq[Rect]
    for node in list.nodes:
      if node.kind == nkText:
        textBoxes.add node.screenBox
    require textBoxes.len == 2
    let lineHeight = svg.layers[0].textLayout.fonts[0].lineHeight
    check lineHeight > 0
    check textBoxes[0].h == lineHeight
    check textBoxes[1].h == lineHeight
    check textBoxes[1].w > textBoxes[0].w

  test "preserves ordered paints, vector primitives and ellipse geometry":
    let svg = newSvgMtsdfResource(mixedSvg, longEdge = 64)
    check svg.size == vec2(80, 40)
    check svg.elementCount == 3
    check svg.len == 4
    check svg.layers[0].kind == slkMtsdfFill
    check svg.layers[0].paint.rgba == rgba(204, 114, 38, 128)
    check svg.layers[1].kind == slkStrokeMesh
    check svg.layers[1].paint.rgba == rgba(16, 32, 48, 255)
    check svg.layers[2].kind == slkCircle
    check svg.layers[3].kind == slkEllipse
    check svg.image == svg.layers[0].image
    check abs(svg.pixelRange - 6) < 0.001

    var list: RenderList
    let last = list.addSvgMtsdf(rect(10, 20, 160, 80), svg)
    check last.int == 6
    check list.rootIds.len == 4
    check list.nodes[0].kind == nkMtsdfImage
    check list.nodes[0].mtsdfImage.fill.color == rgba(204, 114, 38, 128)
    check list.nodes[1].kind == nkTransform
    check list.nodes[2].fill.color == rgba(16, 32, 48, 255)
    check list.nodes[2].drawOps[0].kind == dkFilledQuad
    check list.nodes[3].kind == nkTransform
    check list.nodes[3].childCount == 1
    check list.nodes[3].transform.translation == vec2(122, 60)
    check list.nodes[4].parent == FigIdx(3)
    check list.nodes[4].drawOps[0].kind == dkCircle
    check list.nodes[6].drawOps[0].kind == dkEllipse
    check list.nodes[6].drawStroke.weight == 1

  test "appends tinted layers under an existing parent":
    let svg = newSvgMtsdfResource(mixedSvg, longEdge = 32)
    var list: RenderList
    let parent = list.addRoot(Fig(kind: nkFrame))
    let tint = fill(rgba(10, 20, 30, 255))
    discard list.addSvgMtsdf(rect(0, 0, 80, 40), svg, tint, parent = parent)
    check list.rootIds == @[parent]
    check list.nodes[0].childCount == 4
    check list.nodes[1].mtsdfImage.fill == tint
    check list.nodes[3].fill == tint
    check list.nodes[5].fill == tint
    check list.nodes[5].drawStroke.fill == tint
    check list.nodes[7].fill == tint
    check list.nodes[7].drawStroke.fill == tint

  test "connected strokes use a unified outline and simple lines stay native":
    let connected = newSvgMtsdfResource(
      """<svg viewBox="0 0 40 40"><path d="M2 3 L10 3 Q20 3 20 10 C20 20 30 20 30 30"
      fill="none" stroke="black" stroke-linecap="round"/></svg>"""
    )
    check connected.len == 1
    check connected.layers[0].kind == slkStrokeMesh
    check connected.image.isNil
    let line = newSvgMtsdfResource(
      """<svg viewBox="0 0 40 40"><line x1="2" y1="3" x2="20" y2="10"
      stroke="black"/></svg>"""
    )
    check line.len == 1
    check line.layers[0].kind == slkStrokePath
    check line.image.isNil
    var list: RenderList
    discard list.addSvgMtsdf(rect(5, 7, 80, 80), line)
    check list.nodes[0].kind == nkTransform
    check list.nodes[1].drawOps.len == 1
    check list.nodes[1].drawOps[0].kind == dkLine

  test "anonymous resources have distinct image identities":
    let a = newSvgMtsdfResource(
      "<svg viewBox=\"0 0 10 10\"><path d=\"M1 1 L9 1 L5 9 Z\"/></svg>"
    )
    let b = newSvgMtsdfResource(
      "<svg viewBox=\"0 0 10 10\"><circle r=\"4\"/><path d=\"M1 1 L7 1 L4 7 Z\"/></svg>"
    )
    check a.image.id != b.image.id

  test "empty resources leave render lists unchanged":
    var list: RenderList
    check list.addSvgMtsdf(rect(0, 0, 10, 10), SvgMtsdfResource()).int == -1
    check list.len == 0

  test "rejects malformed, invisible and unsupported documents":
    for data in [
      "not XML", "<svg viewBox=\"0 0 10 10\"></svg>",
      "<svg viewBox=\"0 0 10 10\"><rect width=\"10\" height=\"10\" display=\"none\"/></svg>",
      "<svg viewBox=\"0 0 10 10\"><rect width=\"10\" height=\"10\" fill=\"url(#gradient)\"/></svg>",
    ]:
      expect SvgMtsdfError:
        discard newSvgMtsdfResource(data)
    for pixelRange in [0.0, -1.0, Inf, NaN]:
      expect SvgMtsdfError:
        discard newSvgMtsdfResource(mixedSvg, pixelRange = pixelRange)
    expect SvgMtsdfError:
      discard newSvgMtsdfResource(mixedSvg, longEdge = 4, pixelRange = 6)

  test "loads files and translates missing-file errors":
    let svg = newSvgMtsdfResourceFromFile("data/Yellow_Star_with_rounded_edges.svg")
    check svg.len > 0
    expect SvgMtsdfError:
      discard newSvgMtsdfResourceFromFile("data/missing-svg-file.svg")
