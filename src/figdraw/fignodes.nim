import std/[tables, hashes]
export tables, hashes

import thetos/box
import ./figbasics
export figbasics

type
  DrawableKind* = enum
    dkLine
    dkCircle
    dkRectangle
    dkBezier
    dkArc
    dkEllipse
    dkFilledQuad

  DrawableOp* = object
    centeredStroke*: bool ## Center circle/ellipse strokes; defaults to inset.
    case kind*: DrawableKind
    of dkLine:
      a*, b*: Vec2
    of dkCircle:
      center*: Vec2
      radius*: float32
      circleStrokeBounds: Rect
    of dkRectangle:
      box*: Rect
      corners*: CornerRadii
    of dkBezier:
      controls*: seq[Vec2]
      steps*: uint16
    of dkArc:
      arcCenter*: Vec2
      arcRadius*: float32
      startAngle*: float32
      sweepAngle*: float32
      arcSteps*: uint16
    of dkEllipse:
      ellipseCenter*: Vec2
      ellipseRadii*: Vec2
      ellipseStrokeBounds: Rect
    of dkFilledQuad:
      quadVertices*: array[4, Vec2]

  DrawOps* = object
    ## Drawable operations shared between copies of a `Fig`.
    ##
    ## Copying costs an atomic refcount increment. Writes through a `var`
    ## (`add`, `[]=`, `mitems`) copy the operations first when they are shared.
    ops: Box[seq[DrawableOp]]

  RenderList* = object
    nodes*: seq[Fig]
    rootIds*: seq[FigIdx]

  RenderShadows* = array[ShadowCount, RenderShadow]

  Renders* = ref object
    ## Owns value-only render lists. Nodes must never retain their render owner.
    layers*: OrderedTable[ZLevel, RenderList]

  FigIdx* = distinct int16

  Fig* = object
    ## Render payloads are acyclic. Parent links are indexes, not owning refs.
    zlevel*: ZLevel
    parent*: FigIdx = (-1).FigIdx
    flags*: set[FigFlags]
    childCount*: int16

    screenBox*: Rect

    rotation*: float32
    fill*: Fill
    corners*: CornerRadii
    cornerRadiiY*: CornerRadii
      ##\
      ## Vertical radii used when `NfEllipticalCorners` is set.
      ## The `corners` field supplies the horizontal radii.

    case kind*: FigKind
    of nkRectangle:
      shadows*: RenderShadows
      stroke*: RenderStroke
    of nkText:
      textLayout*: GlyphArrangement
      selectionRange*: Slice[int16]
    of nkDrawable:
      drawStroke*: RenderStroke
      drawSteps*: uint16
      drawAa*: float32
      drawOps*: DrawOps
    of nkImage:
      image*: ImageStyle
    of nkMsdfImage:
      msdfImage*: MsdfImageStyle
    of nkMtsdfImage:
      mtsdfImage*: MsdfImageStyle
    of nkBackdropBlur:
      backdropBlur*: BackdropBlurStyle
    of nkOpacityGroup:
      opacity*: float32 ## Opacity applied once to the composited children (0 to 1).
    of nkTransform:
      transform*: TransformStyle
    else:
      discard

static:
  doAssert sizeof(DrawableOp) <= 40,
    "DrawableOp should fit its original variant payload"
  {.warning: "Fig node size: " & $sizeof(Fig).}
  doAssert sizeof(Fig) <= 256,
    "FigNode SIZE: should be at most 256 bytes! Got: " & $sizeof(Fig)

const
  DefaultDrawableBezierSteps* = 48'u16
  DefaultDrawableArcSteps* = 48'u16

proc `$`*(id: FigIdx): string =
  "FigIdx(" & $(int(id)) & ")"

proc `+`*(a, b: FigIdx): FigIdx {.borrow.}
proc `<=`*(a, b: FigIdx): bool {.borrow.}
proc `==`*(a, b: FigIdx): bool {.borrow.}

let emptyDrawOps: seq[DrawableOp] = @[] # never written; avoids a threadvar read

proc toDrawOps*(ops: sink seq[DrawableOp]): DrawOps =
  if ops.len > 0:
    result.ops = box(ops)

converter toDrawOpsConverter*(ops: sink seq[DrawableOp]): DrawOps =
  ## Keeps `drawOps: @[op]` and `node.drawOps = ops` source compatible.
  toDrawOps(ops)

func opsSeq(ops: DrawOps): lent seq[DrawableOp] {.inline.} =
  if ops.ops.isEmpty:
    {.cast(gcsafe), cast(noSideEffect).}:
      return emptyDrawOps
  ops.ops.unsafeGet()

func asSeq*(ops: DrawOps): lent seq[DrawableOp] {.inline.} =
  ## Borrows the operations without copying them.
  ops.opsSeq()

func len*(ops: DrawOps): int {.inline.} =
  ops.opsSeq().len

func `[]`*(ops: DrawOps, index: int): lent DrawableOp {.inline.} =
  ops.opsSeq()[index]

func `[]`*(ops: DrawOps, index: BackwardsIndex): lent DrawableOp {.inline.} =
  ops.opsSeq()[ops.len - int(index)]

func `[]`*(ops: DrawOps, slice: HSlice[int, int]): seq[DrawableOp] =
  ## Copies a range of operations, like slicing a `seq`.
  # Through `toOpenArray`: `seq[slice]` would resolve back to this overload
  # through `toDrawOpsConverter`.
  @(ops.opsSeq().toOpenArray(slice.a, slice.b))

func high*(ops: DrawOps): int {.inline.} =
  ops.len - 1

func low*(ops: DrawOps): int {.inline.} =
  0

func `@`*(ops: DrawOps): seq[DrawableOp] =
  ## Copies the operations into a new `seq`.
  ops.opsSeq()

proc edit*(ops: var DrawOps): var seq[DrawableOp] {.inline.} =
  ## Copy-on-write access for in-place changes, such as
  ## `node.drawOps.edit()[0].box = box`. Copies the operations first when
  ## other `Fig` values share them. Indexing and iteration never copy.
  ops.ops.mget()

proc `[]=`*(ops: var DrawOps, index: int, op: sink DrawableOp) {.inline.} =
  ops.ops.mget()[index] = op

proc add*(ops: var DrawOps, op: sink DrawableOp) =
  ops.ops.mget().add op

proc add*(ops: var DrawOps, more: openArray[DrawableOp]) =
  if more.len > 0:
    ops.ops.mget().add more

proc insert*(ops: var DrawOps, op: sink DrawableOp, index = 0) =
  ops.ops.mget().insert(op, index)

proc delete*(ops: var DrawOps, index: int) =
  ## Removes the operation at `index`, keeping the order of the rest.
  ops.ops.mget().delete(index)

proc del*(ops: var DrawOps, index: int) =
  ## Removes the operation at `index` in O(1) by moving the last one into it.
  ops.ops.mget().del(index)

proc setLen*(ops: var DrawOps, newLen: Natural) =
  if newLen == 0:
    ops.ops = default(Box[seq[DrawableOp]])
  elif newLen != ops.len:
    ops.ops.mget().setLen(newLen)

iterator items*(ops: DrawOps): lent DrawableOp =
  # Index the seq: `for op in ops.opsSeq()` copies every operation. As with a
  # plain seq, the loop body must not replace `ops`.
  for i in 0 ..< ops.opsSeq().len:
    yield ops.opsSeq()[i]

iterator pairs*(ops: DrawOps): (int, lent DrawableOp) =
  for i in 0 ..< ops.opsSeq().len:
    yield (i, ops.opsSeq()[i])

iterator mitems*(ops: var DrawOps): var DrawableOp =
  if not ops.ops.isEmpty:
    for op in ops.ops.mget().mitems:
      yield op

func sameDrawOps*(a, b: DrawOps): bool {.inline.} =
  ## True when both share one operation snapshot. O(1).
  if a.ops.isEmpty or b.ops.isEmpty:
    return a.ops.isEmpty and b.ops.isEmpty
  unsafeAddr(a.opsSeq()) == unsafeAddr(b.opsSeq())

proc validIdx(list: RenderList, idx: FigIdx): bool =
  idx.int >= 0 and idx.int < list.nodes.len

proc checkedFigIdx(idx: int): FigIdx =
  assert idx >= 0 and idx <= high(int16).int
  idx.FigIdx

proc checkNodeCapacity(list: RenderList, addCount: int) =
  assert addCount >= 0
  assert list.nodes.len + addCount <= high(int16).int

proc recomputeChildCounts(list: var RenderList) =
  for node in list.nodes.mitems:
    node.childCount = 0

  for node in list.nodes:
    let parentIdx = node.parent.int
    if parentIdx >= 0:
      assert parentIdx < list.nodes.len
      if list.nodes[parentIdx].childCount ==
          high(typeof(list.nodes[parentIdx].childCount)):
        raise newException(ValueError, "RenderList parent childCount overflow")
      inc list.nodes[parentIdx].childCount

proc shiftIndexes(list: var RenderList, insertIdx, count: int) =
  if count == 0:
    return

  for node in list.nodes.mitems:
    if node.parent.int >= insertIdx:
      node.parent = (node.parent.int + count).FigIdx

  for rootIdx in list.rootIds.mitems:
    if rootIdx.int >= insertIdx:
      rootIdx = (rootIdx.int + count).FigIdx

proc insertNodes(list: var RenderList, insertIdx: int, nodes: openArray[Fig]) =
  let count = nodes.len
  if count == 0:
    return

  assert insertIdx >= 0 and insertIdx <= list.nodes.len
  list.checkNodeCapacity(count)

  let oldLen = list.nodes.len
  list.nodes.setLen(oldLen + count)
  for idx in countdown(oldLen - 1, insertIdx):
    list.nodes[idx + count] = list.nodes[idx]

  for idx, node in nodes:
    list.nodes[insertIdx + idx] = node

template pairs*(r: Renders): auto =
  r.layers.pairs()

iterator childIndex*(nodes: openArray[Fig], current: FigIdx): FigIdx =
  ## Iterates through a borrowed view to avoid copying a RenderList's node sequence.
  let childCnt = nodes[current.int].childCount

  var idx = current.int + 1
  var cnt = 0
  while cnt < childCnt:
    if idx >= nodes.len:
      break
    if nodes[idx.int].parent == current:
      cnt.inc()
      yield idx.FigIdx
    idx.inc()

proc childInsertIndex(list: RenderList, parentIdx: FigIdx, childPos: Natural): int =
  assert list.validIdx(parentIdx)

  let childCount = list.nodes[parentIdx.int].childCount.int
  assert childPos.int <= childCount
  if childPos.int == childCount:
    return list.nodes.len

  var pos = 0
  for childIdx in list.nodes.childIndex(parentIdx):
    if pos == childPos.int:
      return childIdx.int
    inc pos

  assert false

proc rootInsertIndex(list: RenderList, rootPos: Natural): int =
  assert rootPos.int <= list.rootIds.len
  if rootPos.int == list.rootIds.len:
    list.nodes.len
  else:
    list.rootIds[rootPos.int].int

proc hasRootIdx(list: RenderList, idx: int): bool =
  for rootIdx in list.rootIds:
    if rootIdx.int == idx:
      return true

proc validateRootIds(list: RenderList) =
  for rootIdx in list.rootIds:
    assert list.validIdx(rootIdx)
    assert list.nodes[rootIdx.int].parent.int < 0

  for idx, node in list.nodes:
    if node.parent.int < 0:
      assert list.hasRootIdx(idx)

proc remappedNodes(list: RenderList, insertIdx: int, parentIdx: FigIdx): seq[Fig] =
  list.validateRootIds()
  result = newSeqOfCap[Fig](list.nodes.len)
  for idx, node in list.nodes:
    var newNode = node
    if node.parent.int < 0:
      newNode.parent = parentIdx
    else:
      assert node.parent.int < list.nodes.len
      newNode.parent = checkedFigIdx(insertIdx + node.parent.int)
    result.add newNode

proc relevelNodes(nodes: var seq[Fig], lvl: ZLevel) =
  for node in nodes.mitems:
    node.zlevel = lvl

proc strokeBounds*(op: DrawableOp): Rect =
  ## Prepared local bounds for a centered circle or ellipse stroke.
  ## Raises ValueError for other drawable kinds.
  case op.kind
  of dkCircle:
    op.circleStrokeBounds
  of dkEllipse:
    op.ellipseStrokeBounds
  else:
    raise newException(ValueError, "stroke bounds require a circle or ellipse")

proc `strokeBounds=`*(op: var DrawableOp, bounds: Rect) =
  ## Set prepared local bounds for a centered circle or ellipse stroke.
  ## Raises ValueError for other drawable kinds.
  case op.kind
  of dkCircle:
    op.circleStrokeBounds = bounds
  of dkEllipse:
    op.ellipseStrokeBounds = bounds
  else:
    raise newException(ValueError, "stroke bounds require a circle or ellipse")

proc prepareDrawableStroke*(node: var Fig) =
  ## Refresh centered stroke bounds after changing drawable geometry or stroke weight.
  ## Raw drawables remain inset unless `centeredStroke` is enabled.
  if node.kind != nkDrawable:
    return
  var needsBounds = false
  for op in node.drawOps:
    if op.centeredStroke and op.kind in {dkCircle, dkEllipse}:
      needsBounds = true
      break
  if not needsBounds:
    return # Leave shared operations shared.
  let halfWidth = max(0.0'f32, node.drawStroke.weight) * 0.5'f32
  for op in node.drawOps.mitems:
    if op.centeredStroke:
      case op.kind
      of dkCircle:
        let radius = max(0.0'f32, op.radius) + halfWidth
        op.strokeBounds =
          rect(op.center.x - radius, op.center.y - radius, radius * 2, radius * 2)
      of dkEllipse:
        let radii = vec2(
          max(0.0'f32, op.ellipseRadii.x) + halfWidth,
          max(0.0'f32, op.ellipseRadii.y) + halfWidth,
        )
        op.strokeBounds = rect(
          op.ellipseCenter.x - radii.x,
          op.ellipseCenter.y - radii.y,
          radii.x * 2,
          radii.y * 2,
        )
      else:
        discard

proc drawableLine*(a, b: Vec2): DrawableOp =
  DrawableOp(kind: dkLine, a: a, b: b)

proc drawableLine*(x1: float32, y1: float32, x2: float32, y2: float32): DrawableOp =
  drawableLine(vec2(x1, y1), vec2(x2, y2))

proc drawableCircle*(center: Vec2, radius: float32): DrawableOp =
  DrawableOp(kind: dkCircle, center: center, radius: radius)

proc drawableCircle*(x: float32, y: float32, radius: float32): DrawableOp =
  drawableCircle(vec2(x, y), radius)

proc drawableEllipse*(center, radii: Vec2): DrawableOp =
  ## Creates a filled and/or stroked axis-aligned ellipse drawable op.
  DrawableOp(kind: dkEllipse, ellipseCenter: center, ellipseRadii: radii)

proc drawableEllipse*(x, y, radiusX, radiusY: float32): DrawableOp =
  drawableEllipse(vec2(x, y), vec2(radiusX, radiusY))

proc drawableFilledQuad*(vertices: array[4, Vec2]): DrawableOp =
  ## Create a filled convex quad with vertices in perimeter order.
  DrawableOp(kind: dkFilledQuad, quadVertices: vertices)

proc drawableRect*(
    box: Rect, corners: CornerRadii = [0'u16, 0'u16, 0'u16, 0'u16]
): DrawableOp =
  DrawableOp(kind: dkRectangle, box: box, corners: corners)

proc drawableBezier*(controls: openArray[Vec2], steps: uint16): DrawableOp =
  ## Creates a stroked Bezier drawable op.
  ## `steps = 0` inherits the owning `nkDrawable.drawSteps` or uses adaptive spans.
  DrawableOp(kind: dkBezier, controls: @controls, steps: steps)

proc drawableBezier*(controls: openArray[Vec2]): DrawableOp =
  drawableBezier(controls, 0)

proc drawableBezier*(p0, p1, p2: Vec2, steps: uint16): DrawableOp =
  drawableBezier([p0, p1, p2], steps)

proc drawableBezier*(p0, p1, p2: Vec2): DrawableOp =
  drawableBezier(p0, p1, p2, 0)

proc drawableBezier*(p0, p1, p2, p3: Vec2, steps: uint16): DrawableOp =
  drawableBezier([p0, p1, p2, p3], steps)

proc drawableBezier*(p0, p1, p2, p3: Vec2): DrawableOp =
  drawableBezier(p0, p1, p2, p3, 0'u16)

proc drawableArc*(
    center: Vec2,
    radius: float32,
    startAngle: float32,
    sweepAngle: float32,
    steps: uint16,
): DrawableOp =
  ## Creates a stroked circular arc drawable op. Angles are radians.
  ## `steps = 0` inherits the owning `nkDrawable.drawSteps` or uses adaptive spans.
  DrawableOp(
    kind: dkArc,
    arcCenter: center,
    arcRadius: radius,
    startAngle: startAngle,
    sweepAngle: sweepAngle,
    arcSteps: steps,
  )

proc drawableArc*(
    center: Vec2, radius: float32, startAngle: float32, sweepAngle: float32
): DrawableOp =
  drawableArc(center, radius, startAngle, sweepAngle, 0'u16)

proc drawableArc*(
    x, y, radius, startAngle, sweepAngle: float32, steps: uint16
): DrawableOp =
  drawableArc(vec2(x, y), radius, startAngle, sweepAngle, steps)

proc drawableArc*(x, y, radius, startAngle, sweepAngle: float32): DrawableOp =
  drawableArc(vec2(x, y), radius, startAngle, sweepAngle, 0)

proc clear*(list: var RenderList) =
  list.nodes.setLen(0)
  list.rootIds.setLen(0)

func len*(list: RenderList): int =
  list.nodes.len

proc addRoot*(list: var RenderList, root: sink Fig): FigIdx {.discardable.} =
  ## Appends `root` to `list.nodes`, sets `root.parent = -1`, and adds the
  ## node index to `list.rootIds`.
  ##
  ## Cost: amortized O(1). This does not rewrite existing node indexes.
  ##
  ## Returns the root's index within `list.nodes`.
  let newIdx = list.nodes.len
  assert newIdx <= high(int16).int

  var rootNode = move root
  rootNode.parent = (-1).FigIdx
  list.nodes.add move rootNode
  result = newIdx.FigIdx
  list.rootIds.add result

proc insertRoot*(
    list: var RenderList, root: Fig, rootPos: Natural
): FigIdx {.discardable.} =
  ## Inserts `root` into `list` at `rootPos` in root order.
  ##
  ## Existing node indexes, root indexes, and child counts are recomputed.
  ##
  ## Cost: O(n) in `list.nodes.len` because nodes may be shifted, root and
  ## parent indexes may be rewritten, and child counts are recomputed.
  let insertIdx = list.rootInsertIndex(rootPos)
  list.shiftIndexes(insertIdx, 1)

  var rootNode = root
  rootNode.parent = (-1).FigIdx
  list.insertNodes(insertIdx, [rootNode])

  result = insertIdx.FigIdx
  list.rootIds.insert(result, rootPos.int)
  list.recomputeChildCounts()

proc addChild*(
    list: var RenderList, parentIdx: FigIdx, child: sink Fig
): FigIdx {.discardable.} =
  ## Appends `child` to `list.nodes`, sets `child.parent` from `parentIdx`,
  ## and increments the parent's `childCount`.
  ##
  ## Cost: amortized O(1). This does not rewrite existing node indexes.
  ##
  ## Returns the child's index within `list.nodes`.
  let pidx = parentIdx.int
  assert pidx >= 0 and pidx < list.nodes.len

  let newIdx = list.nodes.len
  assert newIdx <= high(int16).int

  if list.nodes[pidx].childCount == high(typeof(list.nodes[pidx].childCount)):
    raise newException(ValueError, "RenderList parent childCount overflow")
  inc list.nodes[pidx].childCount

  var childNode = move child
  childNode.parent = parentIdx
  list.nodes.add move childNode
  result = newIdx.FigIdx

proc insertChild*(
    list: var RenderList, parentIdx: FigIdx, child: Fig, childPos: Natural
): FigIdx {.discardable.} =
  ## Inserts `child` under `parentIdx` at `childPos` in child order.
  ##
  ## Existing node indexes, root indexes, and child counts are recomputed.
  ##
  ## Cost: O(n) in `list.nodes.len` because the insert position is found by
  ## scanning children, nodes may be shifted, indexes may be rewritten, and
  ## child counts are recomputed.
  let insertIdx = list.childInsertIndex(parentIdx, childPos)
  list.shiftIndexes(insertIdx, 1)

  let shiftedParentIdx =
    if parentIdx.int >= insertIdx:
      (parentIdx.int + 1).FigIdx
    else:
      parentIdx

  var childNode = child
  childNode.parent = shiftedParentIdx
  list.insertNodes(insertIdx, [childNode])

  result = insertIdx.FigIdx
  list.recomputeChildCounts()

proc insertChildren*(
    list: var RenderList, parentIdx: FigIdx, children: RenderList, childPos: Natural
): seq[FigIdx] {.discardable.} =
  ## Inserts `children` under `parentIdx` at `childPos` in child order.
  ##
  ## Roots from `children.rootIds` become children of `parentIdx`. Internal
  ## child relationships from `children.nodes` are preserved.
  ##
  ## Cost: O(n + m), where `n` is `list.nodes.len` and `m` is
  ## `children.nodes.len`. Existing nodes may be shifted, destination indexes
  ## may be rewritten, inserted nodes are copied and remapped, and child counts
  ## are recomputed.
  assert list.validIdx(parentIdx)
  if children.nodes.len == 0:
    return @[]

  let insertIdx = list.childInsertIndex(parentIdx, childPos)
  list.shiftIndexes(insertIdx, children.nodes.len)

  let shiftedParentIdx =
    if parentIdx.int >= insertIdx:
      (parentIdx.int + children.nodes.len).FigIdx
    else:
      parentIdx

  let nodes = children.remappedNodes(insertIdx, shiftedParentIdx)
  list.insertNodes(insertIdx, nodes)

  for rootIdx in children.rootIds:
    assert rootIdx.int >= 0 and rootIdx.int < children.nodes.len
    result.add checkedFigIdx(insertIdx + rootIdx.int)

  list.recomputeChildCounts()

proc addChildren*(
    list: var RenderList, parentIdx: FigIdx, children: RenderList
): seq[FigIdx] {.discardable.} =
  ## Appends roots from `children.rootIds` as children of `parentIdx`.
  ##
  ## Cost: O(n + m), where `n` is `list.nodes.len` and `m` is
  ## `children.nodes.len`, because inserted nodes are copied and remapped and
  ## child counts are recomputed.
  result = list.insertChildren(
    parentIdx, children, list.nodes[parentIdx.int].childCount.Natural
  )

proc `[]`*(renders: Renders, lvl: ZLevel): var RenderList =
  if lvl notin renders.layers:
    renders.layers[lvl] = RenderList()
  renders.layers[lvl]

proc newRenders*(): Renders =
  Renders(layers: initOrderedTable[ZLevel, RenderList]())

iterator pairs*(renders: Renders): (ZLevel, RenderList) =
  ## Iterates the render layers as value copies.
  for level, list in renders.layers.pairs():
    yield (level, list)

proc setLayer*(renders: Renders, lvl: ZLevel, list: sink RenderList) =
  renders.layers[lvl] = move list

proc clear*(renders: Renders) =
  renders.layers.clear()

func len*(renders: Renders, lvl: ZLevel): int =
  if lvl in renders.layers:
    renders.layers[lvl].nodes.len
  else:
    0

proc addRoot*(renders: Renders, lvl: ZLevel, root: Fig): FigIdx {.discardable.} =
  ## Adds a root to the layer for `lvl`, creating the layer if needed.
  ##
  ## Cost: amortized O(1) for the target layer, plus ordered-table lookup.
  var node = root
  node.zlevel = lvl
  result = renders[lvl].addRoot(node)

proc insertRoot*(
    renders: Renders, lvl: ZLevel, root: Fig, rootPos: Natural
): FigIdx {.discardable.} =
  ## Inserts a root into the layer for `lvl`, creating the layer if needed.
  ##
  ## Cost: O(n) in the target layer's node count, plus ordered-table lookup.
  var node = root
  node.zlevel = lvl
  result = renders[lvl].insertRoot(node, rootPos)

proc addRoot*(renders: Renders, root: Fig): FigIdx {.discardable.} =
  ## Adds a root to the layer for `root.zlevel`.
  ##
  ## Cost: amortized O(1) for the target layer, plus ordered-table lookup.
  result = renders.addRoot(root.zlevel, root)

proc insertRoot*(
    renders: Renders, root: Fig, rootPos: Natural
): FigIdx {.discardable.} =
  ## Inserts a root into the layer for `root.zlevel`.
  ##
  ## Cost: O(n) in the target layer's node count, plus ordered-table lookup.
  result = renders.insertRoot(root.zlevel, root, rootPos)

proc addChild*(
    renders: Renders, lvl: ZLevel, parentIdx: FigIdx, child: Fig
): FigIdx {.discardable.} =
  ## Adds a child to the layer for `lvl`, creating the layer if needed.
  ## The child is forced to the same zlevel as its parent layer.
  ##
  ## Cost: amortized O(1) for the target layer, plus ordered-table lookup.
  var node = child
  node.zlevel = lvl
  result = renders[lvl].addChild(parentIdx, node)

proc insertChild*(
    renders: Renders, lvl: ZLevel, parentIdx: FigIdx, child: Fig, childPos: Natural
): FigIdx {.discardable.} =
  ## Inserts a child into the layer for `lvl`, creating the layer if needed.
  ## The child is forced to the same zlevel as its parent layer.
  ##
  ## Cost: O(n) in the target layer's node count, plus ordered-table lookup.
  var node = child
  node.zlevel = lvl
  result = renders[lvl].insertChild(parentIdx, node, childPos)

proc insertChildren*(
    renders: Renders,
    lvl: ZLevel,
    parentIdx: FigIdx,
    children: RenderList,
    childPos: Natural,
): seq[FigIdx] {.discardable.} =
  ## Inserts children into the layer for `lvl`, creating the layer if needed.
  ## Inserted children are forced to the same zlevel as their parent layer.
  ##
  ## Cost: O(n + m), where `n` is the target layer's node count and `m` is
  ## `children.nodes.len`, plus ordered-table lookup.
  var nodes = children.remappedNodes(0, (-1).FigIdx)
  nodes.relevelNodes(lvl)

  var childList = RenderList(nodes: nodes, rootIds: children.rootIds)
  childList.recomputeChildCounts()
  result = renders[lvl].insertChildren(parentIdx, childList, childPos)

proc addChildren*(
    renders: Renders, lvl: ZLevel, parentIdx: FigIdx, children: RenderList
): seq[FigIdx] {.discardable.} =
  ## Appends children to the layer for `lvl`, creating the layer if needed.
  ##
  ## Cost: O(n + m), where `n` is the target layer's node count and `m` is
  ## `children.nodes.len`, plus ordered-table lookup.
  result = renders.insertChildren(
    lvl, parentIdx, children, renders[lvl].nodes[parentIdx.int].childCount.Natural
  )

proc contains*(r: Renders, lvl: ZLevel): bool =
  r.layers.contains(lvl)
