## Measures RenderFragments costs that a thetos-backed redesign would target.
##
##   nim r -d:release tests/bench_renderfragments.nim
##
## The scene is a base root with group fragments, and each group holds leaf
## fragments. A leaf has a rect container, a text label and a drawable. One leaf
## in `ParagraphEvery` also carries a wrapped paragraph. The Merenda-side copy
## and isolate passes mirror `merenda/nimkit/drawing/renderscenes.nim`.

import std/[algorithm, monotimes, os, strformat, times]

import figdraw
import figdraw/commons
import figdraw/fignodes
import figdraw/renderfragments
import figdraw/utils/drawprimitives

const
  Samples = 9
  LeavesPerGroup = 10
  ParagraphEvery = 10
  Label = "Settings › Display › Resolution"
  Paragraph =
    "Typesetting balances the measure against word spacing so every line " &
    "reads evenly and paragraphs keep a steady texture without rivers of " &
    "white space running through columns. Hyphenation helps narrow justified " &
    "settings most of all, and a renderer that copies every glyph sequence " &
    "each frame pays for the whole paragraph even when nothing changed."

type
  Payloads = object
    label: GlyphArrangement
    paragraph: GlyphArrangement

  Scene = object
    tree: RenderFragments
    groups: seq[RenderFragmentHandle]
    leaves: seq[RenderFragmentHandle]
    contents: seq[RenderList] ## Merenda-style slot cache of leaf contents.

var sink0: int

proc median(values: var seq[float]): float =
  values.sort()
  values[values.len div 2]

template timeIt(body: untyped): float =
  ## Median elapsed nanoseconds across `Samples` runs after one warm-up.
  var timings: seq[float]
  for sample in 0 .. Samples:
    let start = getMonoTime()
    body
    let elapsed = (getMonoTime() - start).inNanoseconds.float
    if sample > 0:
      timings.add elapsed
  timings.median()

proc loadPayloads(): Payloads =
  let typefaceId =
    loadTypeface("Ubuntu.ttf", readFile(figDataDir() / "Ubuntu.ttf"), TTF)
  let font = FigFont(typefaceId: typefaceId, size: 14, language: "en")
  result.label =
    typeset(rect(0, 0, 300, 20), [(fs(font), Label)], minContent = false, wrap = false)
  result.paragraph = typeset(
    rect(0, 0, 320, 400), [(fs(font), Paragraph)], minContent = false, wrap = true
  )

proc leafContents(payloads: Payloads, index: int): RenderList =
  let box = rect(0, float32(index) * 24, 320, 24)
  let root = result.addRoot(Fig(kind: nkRectangle, screenBox: box))
  discard
    result.addChild(root, Fig(kind: nkText, screenBox: box, textLayout: payloads.label))
  discard
    result.addChild(root, figCircle(rect(4, 4, 16, 16), fill(rgba(40, 120, 220, 255))))
  if index mod ParagraphEvery == 0:
    discard result.addChild(
      root, Fig(kind: nkText, screenBox: box, textLayout: payloads.paragraph)
    )

proc groupContents(index: int): RenderList =
  discard result.addRoot(
    Fig(kind: nkRectangle, screenBox: rect(0, float32(index) * 240, 320, 240))
  )

proc buildScene(payloads: Payloads, leafCount: int): Scene =
  result.tree = newRenderFragments()
  let base = result.tree.nodeCursor(
    0.ZLevel, result.tree.addRoot(0.ZLevel, Fig(kind: nkRectangle))
  )
  let groupCount = (leafCount + LeavesPerGroup - 1) div LeavesPerGroup
  for group in 0 ..< groupCount:
    let handle = result.tree.attachChildFragment(base, group, groupContents(group))
    result.groups.add handle
    let groupRoot = result.tree.fragmentRoots(handle)[0]
    for slot in 0 ..< LeavesPerGroup:
      let index = group * LeavesPerGroup + slot
      if index >= leafCount:
        break
      let contents = payloads.leafContents(index)
      result.contents.add contents
      result.leaves.add result.tree.attachChildFragment(groupRoot, slot, contents)

# Merenda's app-to-render copies, reproduced from renderscenes.nim.

proc copyRenderList(list: RenderList): RenderList =
  result.nodes = newSeqOfCap[Fig](list.nodes.len)
  for node in list.nodes:
    result.nodes.add node
  result.rootIds = newSeqOfCap[FigIdx](list.rootIds.len)
  for root in list.rootIds:
    result.rootIds.add root

proc isolateSequence[T](values: openArray[T]): seq[T] =
  result = newSeqOfCap[T](values.len)
  for value in values:
    result.add value

proc isolateGlyphArrangement(layout: GlyphArrangement): GlyphArrangement =
  result = layout
  result.lines = layout.lines.isolateSequence()
  result.spans = layout.spans.isolateSequence()
  result.fonts = layout.fonts.isolateSequence()
  result.spanColors = layout.spanColors.isolateSequence()
  if layout.isGlyphView():
    return
  result.sourceRunes = layout.sourceRunes.copyUtf8Runes()
  result.arrangedGlyphs = layout.arrangedGlyphs.isolateSequence()
  if layout.sourceRunes.sameUtf8Runes(layout.runes):
    result.runes = result.sourceRunes
  else:
    result.runes = layout.runes.copyUtf8Runes()
  result.positions = layout.positions.isolateSequence()
  result.selectionRects = layout.selectionRects.isolateSequence()

proc isolateFig(node: Fig): Fig =
  result = node
  case node.kind
  of nkText:
    result.textLayout = node.textLayout.isolateGlyphArrangement()
  of nkDrawable:
    result.drawOps = node.drawOps.asSeq().isolateSequence()
  else:
    discard

proc isolateRenderList(list: RenderList): RenderList =
  result.nodes = newSeqOfCap[Fig](list.nodes.len)
  for node in list.nodes:
    result.nodes.add node.isolateFig()
  result.rootIds = list.rootIds.isolateSequence()

# Traversal in the shape `figrender` uses: roots, then recursive `children`.

proc walk(tree: RenderFragments, cursor: RenderCursor): int =
  result = 1 + int(tree[cursor].screenBox.w)
  for child in tree.children(cursor):
    result += tree.walk(child)

proc walkFrame(tree: RenderFragments): int =
  for root in tree.roots(0.ZLevel):
    result += tree.walk(root)

proc report(name: string, nanos: float, ops = 1) =
  let per = nanos / float(ops)
  if per >= 1e6:
    echo &"  {name:<44} {per / 1e6:10.3f} ms"
  else:
    echo &"  {name:<44} {per / 1e3:10.2f} us"

proc run(payloads: Payloads, leafCount: int) =
  var scene = payloads.buildScene(leafCount)
  var nodeCount = 0
  for list in scene.contents:
    nodeCount += list.nodes.len
  echo &"\n{leafCount} leaf fragments, {scene.groups.len} groups, {nodeCount} leaf nodes"

  echo " full frame"
  report "traverse roots/children", timeIt(sink0 += scene.tree.walkFrame())
  report "materialize", timeIt(sink0 += scene.tree.materialize()[0.ZLevel].nodes.len)
  report "Merenda copyRenderList, all leaves",
    timeIt(
      for list in scene.contents:
        sink0 += list.copyRenderList().nodes.len
    )
  report "Merenda isolateRenderList, all leaves",
    timeIt(
      for list in scene.contents:
        sink0 += list.isolateRenderList().nodes.len
    )

  echo " per operation"
  let ops = min(leafCount, 200)
  let stride = max(1, leafCount div ops)
  var t: float
  t = timeIt:
    for i in 0 ..< 1000:
      var copied = scene.contents[1].nodes[1]
      copied.rotation += 1
      sink0 += int(copied.rotation)
  report "Fig copy, label text", t, 1000
  t = timeIt:
    for i in 0 ..< 1000:
      var copied = scene.contents[0].nodes[3]
      copied.rotation += 1
      sink0 += int(copied.rotation)
  report "Fig copy, paragraph text", t, 1000
  t = timeIt:
    for i in 0 ..< ops:
      let leaf = i * stride
      scene.leaves[leaf] = scene.tree.replaceFragment(
        scene.leaves[leaf], scene.contents[leaf].copyRenderList()
      )
  report "replaceFragment (leaf, copied contents)", t, ops
  let last = scene.groups.len - 1
  let groupRoot = scene.tree.fragmentRoots(scene.groups[last])[0]
  t = timeIt:
    for i in 0 ..< ops:
      let leaf = last * LeavesPerGroup
      scene.leaves[leaf] =
        scene.tree.moveFragment(scene.leaves[leaf], groupRoot, i mod LeavesPerGroup)
  report "moveFragment (reorder in last group)", t, ops
  t = timeIt:
    for i in 0 ..< ops:
      let leaf = scene.leaves.len - 1
      scene.tree.removeFragment(scene.leaves[leaf])
      scene.leaves[leaf] = scene.tree.attachChildFragment(
        groupRoot, 0, scene.contents[leaf].copyRenderList()
      )
  report "removeFragment + attach (last leaf)", t, ops
  t = timeIt:
    for i in 0 ..< ops:
      discard scene.tree.insertChild(0.ZLevel, 0.FigIdx, Fig(kind: nkRectangle), 0)
      scene.tree.updateNode(
        scene.tree.nodeCursor(0.ZLevel, 0.FigIdx), Fig(kind: nkRectangle)
      )
  report "base insertChild + node update", t, ops

when isMainModule and not defined(benchNoMain):
  let payloads = loadPayloads()
  echo &"label glyphs: {payloads.label.glyphCount}, paragraph glyphs: {payloads.paragraph.glyphCount}"
  for leafCount in [100, 500, 2000]:
    payloads.run(leafCount)
  if sink0 == 42:
    echo "unlikely"
