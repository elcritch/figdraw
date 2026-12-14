## Drag a corner to reveal more of the grid. Escape closes the window.
## Pass --sweep for a short automatic resize or set FRAME_DELAY_MS=25
## to simulate a renderer that needs more than one refresh interval.
import std/[monotimes, os, strutils, times]
import figdraw
import figdraw/windowing/siwinshim

type
  Job = object
    frame: Frame
    size: Vec2
    stop: bool

  Worker = object
    renderer: FigRenderer[SiwinRenderBackend]
    jobs: RChan[Job]
    delayMs: int
    resizes, missed: int

proc scene(size: Vec2): Renders =
  result = newRenders()
  const
    edge = 12
    pitch = 40
    gap = 2
    major = 10 * pitch
  let
    width = size.x.int
    height = size.y.int
    gold = rgba(255, 195, 52, 255)
    cyan = rgba(40, 225, 222, 255)

  template panel(x, y, w, h: int, tint: untyped) =
    discard result.addRoot(
      0.ZLevel,
      Fig(
        kind: nkRectangle,
        screenBox: rect(x.float32, y.float32, w.float32, h.float32),
        fill: tint,
      ),
    )

  # Keep the origin fixed. The viewport and border hide incomplete cells.
  for y in countup(edge, height - edge - 1, pitch):
    for x in countup(edge, width - edge - 1, pitch):
      let shade =
        if ((x - edge) div pitch + (y - edge) div pitch) mod 2 == 0:
          rgba(26, 42, 70, 255)
        else:
          rgba(43, 65, 98, 255)
      panel(x, y, pitch - gap, pitch - gap, shade)

  for x in countup(edge + major - 3, width - edge - 1, major):
    panel(x, 0, 4, height, cyan)
  for y in countup(edge + major - 3, height - edge - 1, major):
    panel(0, y, width, 4, gold)

  panel(0, 0, width, edge, cyan)
  panel(0, 0, edge, height, cyan)
  panel(width - edge, 0, edge, height, gold)
  panel(0, height - edge, width, edge, gold)

proc render(worker: ptr Worker) {.thread.} =
  # The worker owns the detached renderer until the window thread joins it.
  {.cast(gcsafe).}:
    while true:
      let job = worker.jobs.recv()
      if job.stop:
        break
      if worker.delayMs > 0:
        sleep(worker.delayMs)
      var nodes = scene(job.size)
      let accepted = worker.renderer.renderDelayedFrame(
        job.frame, nodes, job.size, clearColor = color(0.035, 0.07, 0.14, 1)
      )
      if job.frame.renderingResize:
        inc worker.resizes
        if not accepted:
          inc worker.missed
    worker.renderer.finishPendingFrames()

proc main() =
  var state = Worker(
    renderer: newFigRenderer(atlasSize = 256, backendState = SiwinRenderBackend()),
    jobs: newRChan[Job](1),
    delayMs: max(0, parseInt(getEnv("FRAME_DELAY_MS", "0"))),
  )
  let window =
    newSiwinWindow(size = ivec2(640, 400), title = siwinWindowTitle("Threaded resize"))
  defer:
    state.renderer = nil
    if window.opened:
      window.close()
  state.renderer.setupBackend(window)
  if not state.renderer.supportsDedicatedRenderThread():
    raise newException(ValueError, "Choose Metal or Vulkan for dedicated rendering")
  let target = state.renderer.presentationTarget()
  state.renderer.useDedicatedRenderThread()

  let jobs = state.jobs
  proc enqueue(job: Job) =
    # Keep only the newest queued frame. The worker may already be drawing one.
    var old: Job
    if jobs.tryRecv(old):
      old.frame.cancel()
    jobs.send(job)

  var stopping = false
  window.rendersResizeSynchronously = true
  window.eventsHandler.onCloseRequest = proc(e: CloseRequestEvent): bool =
    stopping = true
    false # Keep the native surface alive until the worker has stopped.
  window.eventsHandler.onKey = proc(e: KeyEvent) =
    if e.pressed and e.key == Key.escape:
      stopping = true
  window.eventsHandler.onRender = proc(e: RenderEvent) =
    target.updatePresentationTarget(e.window)
    let frame = e.frame
    frame.delay()
    enqueue(Job(frame: frame, size: e.window.logicalSize()))

  var thread: Thread[ptr Worker]
  createThread(thread, render, state.addr)
  try:
    let sweep = "--sweep" in commandLineParams()
    window.firstStep()
    var step = 0
    var next = getMonoTime() + initDuration(milliseconds = 250)
    while window.opened and not stopping:
      window.step()
      if sweep and window.opened and getMonoTime() >= next:
        inc step
        let delta = (30 - abs(step - 30)).int32
        window.size = ivec2(640 + delta * 8, 400 + delta * 5)
        if step == 60:
          break
        next = getMonoTime() + initDuration(milliseconds = 8)
  finally:
    window.eventsHandler = WindowEventsHandler()
    enqueue(Job(stop: true))
    when defined(windows):
      # A Vulkan driver can still send messages to the window during shutdown.
      while thread.running:
        discard sharedSiwinGlobals().pollEvents()
        sleep(1)
    joinThread(thread)
  echo state.resizes, " synchronized resize frames, ", state.missed, " missed"

when isMainModule:
  main()
