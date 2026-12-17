## Shared payloads under load: text and drawable payloads shared between `Fig`
## copies, copy-on-write edits through `edit()`, `DrawOps` seq operations,
## fragment replace/move/reattach, and a worker thread that reads every frame's
## render list while the app thread keeps editing its own copies.
##
## The title reports worker checks and mismatches. A mismatch means an edit
## reached storage that an older snapshot still shared; it should stay 0.
##
##   nim r examples/siwin_shared_payloads.nim
##
## Environment: `SHARED_PAYLOADS_FRAMES=<n>` exits after n frames and prints
## stats; `SHARED_PAYLOADS_SHOT=<path>.png` saves a screenshot at frame 240.

import
  std/[algorithm, atomics, isolation, math, monotimes, os, strformat, strutils, times]
import sigils/rchannels
import pixie

import figdraw
import figdraw/windowing

const
  RunOnce {.booldefine: "figdraw.runOnce".}: bool = false
  CardCount = 6
  ShotFrame = 240
  Paragraph =
    "Shared payloads copy in O(1). Each card edits its own copy of this " &
    "paragraph through edit(), so the cached original must never change while " &
    "the renderer and a worker thread still read older snapshots."
  CardColors = [
    rgba(255, 236, 240, 255),
    rgba(232, 248, 240, 255),
    rgba(232, 238, 255, 255),
    rgba(255, 246, 225, 255),
    rgba(240, 232, 255, 255),
    rgba(228, 246, 250, 255),
  ]

type
  Packet = object
    list: RenderList
    sum: float64
    frame: int

  Payloads = object
    width: float32
    paragraph: GlyphArrangement
    ops: DrawOps
    sum: float64

var
  checked: Atomic[int]
  mismatches: Atomic[int]

proc checksum(list: RenderList): float64 =
  ## Order-dependent sum over the payload data a stray write would change.
  for node in list.nodes:
    case node.kind
    of nkText:
      let layout = node.textLayout
      result += float64(layout.positions.len)
      for p in layout.positions:
        result += p.x.float64 * 0.5 + p.y.float64
      for glyph in layout.arrangedGlyphs:
        result += glyph.pos.y.float64 * 0.25
    of nkDrawable:
      result += float64(node.drawOps.len) * 7
      for op in node.drawOps:
        case op.kind
        of dkLine:
          result += op.a.x + op.a.y * 2 + op.b.x * 3 + op.b.y * 4
        of dkCircle:
          result += op.center.x + op.center.y + op.radius
        else:
          discard
    else:
      result += node.screenBox.x + node.screenBox.y

proc worker(channel: RChan[Packet]) {.thread.} =
  ## Checks each snapshot twice, holding the previous one across the next
  ## frame so both threads release shared payloads.
  var held: Packet
  while true:
    var packet = channel.recv()
    if packet.frame < 0:
      break
    let before = packet.list.checksum()
    sleep(1) # Let the app thread edit its own copies meanwhile.
    let after = packet.list.checksum()
    if before != packet.sum or after != packet.sum:
      mismatches.atomicInc()
    checked.atomicInc()
    held = move packet

proc cardBox(slot: int, size: Vec2): Rect =
  let
    w = (size.x - 80) / 3
    h = (size.y - 140) / 2
  rect(20 + float32(slot mod 3) * (w + 20), 90 + float32(slot div 3) * (h + 20), w, h)

proc payloadSum(payloads: Payloads): float64 =
  RenderList(
    nodes: @[
      Fig(kind: nkText, textLayout: payloads.paragraph),
      Fig(kind: nkDrawable, drawOps: payloads.ops),
    ]
  ).checksum()

proc initPayloads(font: FigFont, width: float32): Payloads =
  result.width = width
  result.paragraph = typeset(
    rect(0, 0, width, 200), [(fs(font), Paragraph)], minContent = false, wrap = true
  )
  var ops: seq[DrawableOp]
  for i in 0 ..< 24:
    ops.add drawableLine(
      vec2(width * i.float32 / 24, 30), vec2(width * (i + 1).float32 / 24, 30)
    )
  result.ops = toDrawOps(ops)
  result.sum = result.payloadSum()

proc cardContents(id: int, box: Rect, payloads: Payloads, frame: int): RenderList =
  ## Card `id` keeps its color wherever it moves. Every third card shows the
  ## shared paragraph untouched; the others wave their own copy.
  let t = frame.float32 * 0.06'f32 + id.float32
  let root = result.addRoot(
    Fig(
      kind: nkRectangle,
      screenBox: box,
      corners: [14'u16, 14, 14, 14],
      fill: CardColors[id mod CardColors.len],
      stroke: RenderStroke(weight: 2, fill: rgba(60, 70, 100, 120)),
    )
  )

  var text = payloads.paragraph
  if id mod 3 != 2:
    let data = addr text.edit() # Unshares once; later writes are in place.
    for i in 0 ..< data[].positions.len:
      let dy = sin(t + i.float32 * 0.35'f32) * 3
      data[].positions[i].y += dy
      data[].arrangedGlyphs[i].pos.y += dy
  discard result.addChild(
    root,
    Fig(
      kind: nkText,
      screenBox: rect(box.x + 14, box.y + 12, box.w - 28, box.h - 90),
      textLayout: text,
    ),
  )

  var ops = payloads.ops
  let wave = addr ops.edit()
  for i in 0 ..< wave[].len:
    wave[][i].a.y = 30 + sin(t + i.float32 * 0.5'f32) * 18
    wave[][i].b.y = 30 + sin(t + (i + 1).float32 * 0.5'f32) * 18
  ops.insert(drawableCircle(vec2(payloads.width * 0.5'f32 + sin(t) * 60, 30), 6), 0)
  if frame mod 2 == 0:
    ops.add drawableCircle(vec2(12, 12), 4)
    ops.delete(ops.high)
  ops.del(1)
  discard result.addChild(
    root,
    Fig(
      kind: nkDrawable,
      screenBox: rect(box.x + 14, box.y + box.h - 70, payloads.width, 60),
      fill: fill(rgba(0, 0, 0, 0)),
      drawStroke: RenderStroke(weight: 2.5, fill: rgba(40, 90, 200, 230)),
      drawOps: ops,
    ),
  )

when isMainModule:
  let
    maxFrames = parseInt(getEnv("SHARED_PAYLOADS_FRAMES", "0"))
    shotPath = getEnv("SHARED_PAYLOADS_SHOT")
    initialSize = ivec2(1000, 700)
    title = siwinWindowTitle("Siwin Shared Payloads")

  when UseVulkanBackend:
    let renderer = newFigRenderer(atlasSize = 512, backendState = SiwinRenderBackend())
    let appWindow =
      newSiwinWindow(renderer, size = initialSize, title = title, vsync = true)
  else:
    let appWindow = newSiwinWindow(size = initialSize, title = title, vsync = true)
    let renderer = newFigRenderer(atlasSize = 512, backendState = SiwinRenderBackend())
  let useAutoScale = appWindow.configureUiScale()
  renderer.setupBackend(appWindow)
  appWindow.title = siwinWindowTitle(renderer, appWindow, "Siwin Shared Payloads")

  let typefaceId =
    loadTypeface("Ubuntu.ttf", readFile(figDataDir() / "Ubuntu.ttf"), TTF)
  let
    font = FigFont(typefaceId: typefaceId, size: 13, language: "en")
    titleFont = FigFont(typefaceId: typefaceId, size: 20, language: "en")

  var
    size = appWindow.logicalSize()
    payloads = initPayloads(font, cardBox(0, size).w - 28)
    tree = newRenderFragments()
    handles: seq[RenderFragmentHandle]
    ids: seq[int] ## Card id shown in each logical slot.
    frame = 0
    stats = (invariantFailures: 0, moves: 0, reattaches: 0)
    sceneNanos, renderNanos: seq[float]
    firstFrameAt, lastFrameAt: MonoTime
    appRunning = true
    workerThread: Thread[RChan[Packet]]
  let toWorker = newRChan[Packet](elements = 4)

  let background =
    tree.nodeCursor(0.ZLevel, tree.addRoot(0.ZLevel, Fig(kind: nkRectangle)))
  let titleIdx = tree.addChild(0.ZLevel, background.index, Fig(kind: nkText))
  for slot in 0 ..< CardCount:
    ids.add slot
    handles.add tree.attachChildFragment(
      background, slot, cardContents(slot, cardBox(slot, size), payloads, 0)
    )

  createThread(workerThread, worker, toWorker)

  proc step() =
    let start = getMonoTime()
    inc frame
    size = appWindow.logicalSize()
    if cardBox(0, size).w - 28 != payloads.width:
      payloads = initPayloads(font, cardBox(0, size).w - 28)

    tree.updateNode(
      background,
      Fig(
        kind: nkRectangle,
        screenBox: rect(0, 0, size.x, size.y),
        fill: linear(rgba(246, 248, 255, 255), rgba(220, 228, 246, 255), axis = fgaY),
      ),
    )
    let label =
      &"frame {frame}   moves {stats.moves}   reattached {stats.reattaches}   " &
      &"worker checked {checked.load}   mismatches {mismatches.load}"
    tree.updateNode(
      tree.nodeCursor(0.ZLevel, titleIdx),
      Fig(
        kind: nkText,
        screenBox: rect(20, 24, size.x - 40, 40),
        textLayout: typeset(
          rect(0, 0, size.x - 40, 40),
          [(fs(titleFont), label)],
          minContent = false,
          wrap = false,
        ),
      ),
    )

    for slot in 0 ..< handles.len:
      handles[slot] = tree.replaceFragment(
        handles[slot], cardContents(ids[slot], cardBox(slot, size), payloads, frame)
      )
    if frame mod 40 == 0:
      # Move the first card to the end; the cards shift one slot left.
      let moved = tree.moveFragment(handles[0], background, handles.len - 1)
      handles.delete(0)
      handles.add moved
      ids.add ids[0]
      ids.delete(0)
      inc stats.moves
    if frame mod 90 == 0:
      let last = handles.len - 1
      tree.removeFragment(handles[last])
      handles[last] = tree.attachChildFragment(
        background, last, cardContents(ids[last], cardBox(last, size), payloads, frame)
      )
      inc stats.reattaches

    # Materialize an owned list with copy-on-write payloads, then move it to the worker.
    var snapshot = tree.materialize()[0.ZLevel]
    let sum = snapshot.checksum()
    toWorker.send(isolate(Packet(list: move snapshot, sum: sum, frame: frame)))
    if payloads.payloadSum() != payloads.sum:
      inc stats.invariantFailures

    let sceneDone = getMonoTime()
    renderer.beginFrame()
    renderer.renderFrame(tree, size)
    renderer.endFrame()
    lastFrameAt = getMonoTime()
    if frame == 1:
      firstFrameAt = lastFrameAt
    sceneNanos.add (sceneDone - start).inNanoseconds.float
    renderNanos.add (lastFrameAt - sceneDone).inNanoseconds.float

    if frame == ShotFrame and shotPath.len > 0:
      renderer.takeScreenshot().writeFile(shotPath)

  appWindow.eventsHandler = WindowEventsHandler(
    onClose: proc(e: CloseEvent) =
      appRunning = false,
    onResize: proc(e: ResizeEvent) =
      appWindow.refreshUiScale(useAutoScale)
      appWindow.redraw(),
    onKey: proc(e: KeyEvent) =
      if e.pressed and e.key == Key.escape:
        close(e.window)
    ,
    onRender: proc(e: RenderEvent) =
      step(),
  )
  appWindow.firstStep()
  appWindow.refreshUiScale(useAutoScale)

  try:
    while appRunning and appWindow.opened:
      appWindow.redraw()
      appWindow.step()
      if (RunOnce and frame >= 1) or (maxFrames > 0 and frame >= maxFrames):
        appRunning = false
  finally:
    toWorker.send(Packet(frame: -1))
    joinThread(workerThread)
    proc percentileMs(values: var seq[float], q: float): float =
      if values.len == 0:
        return 0.0
      values.sort()
      values[min(values.high, int(values.len.float * q))] / 1e6

    let fps =
      if frame > 1:
        float(frame - 1) / ((lastFrameAt - firstFrameAt).inNanoseconds.float / 1e9)
      else:
        0.0
    # Render time includes waiting for the next drawable, so at a fixed refresh
    # rate it absorbs the idle part of the frame; scene time is the app's work.
    echo &"frames={frame} fps={fps:.1f} workerChecked={checked.load} " &
      &"mismatches={mismatches.load} invariantFailures={stats.invariantFailures} " &
      &"moves={stats.moves} reattaches={stats.reattaches} " &
      &"sceneMedianMs={sceneNanos.percentileMs(0.5):.3f} " &
      &"sceneP95Ms={sceneNanos.percentileMs(0.95):.3f} " &
      &"renderInclWaitMedianMs={renderNanos.percentileMs(0.5):.3f}"
    when not defined(emscripten):
      appWindow.close()
