import std/unittest

import chroma
import figdraw/commons
import figdraw/fignodes
import figdraw/figrender
import figdraw/windowing/siwinshim

type FailingContext = ref object of BackendContext
  kindValue: RendererBackendKind
  finishedFrames: bool

var destroyedContexts: int

type DestructionProbe = object
  armed: bool

proc `=destroy`(probe: DestructionProbe) =
  if probe.armed:
    inc destroyedContexts

type CountedContext = ref object of BackendContext
  probe: DestructionProbe

proc installRendererCallback(window: Window) =
  let context = CountedContext(probe: DestructionProbe(armed: true))
  let renderer = newFigRenderer(context, SiwinRenderBackend(window: window))
  window.eventsHandler.onRender = proc(event: RenderEvent) =
    doAssert renderer.backendState.window == event.window

proc exerciseRendererCallback() =
  let window = Window()
  window.installRendererCallback()
  window.eventsHandler.onRender(RenderEvent(window: window))

method kind(ctx: FailingContext): RendererBackendKind =
  ctx.kindValue

method finishPendingFrames(ctx: FailingContext) =
  ctx.finishedFrames = true

method beginFrame(
    ctx: FailingContext, frameSize: Vec2, clearMain: bool, clearMainColor: Color
) =
  discard ctx
  discard frameSize
  discard clearMain
  discard clearMainColor
  raise newException(ValueError, "preferred backend failed")

suite "siwin dedicated rendering":
  test "finishing submitted frames delegates to the active backend":
    let context = FailingContext()
    let renderer = newFigRenderer(context, SiwinRenderBackend())
    renderer.finishPendingFrames()
    check context.finishedFrames

  test "releasing a window releases the renderer captured by its callback":
    destroyedContexts = 0
    exerciseRendererCallback()
    check destroyedContexts == 1

  test "reports platform backend support":
    check not backendSupportsDedicatedRenderThread(rbOpenGL)
    when UseMetalBackend and defined(macosx):
      check backendSupportsDedicatedRenderThread(rbMetal)
    else:
      check not backendSupportsDedicatedRenderThread(rbMetal)
    when UseVulkanBackend:
      check backendSupportsDedicatedRenderThread(rbVulkan)
    else:
      check not backendSupportsDedicatedRenderThread(rbVulkan)

  test "requires a configured presentation target":
    let renderer = newFigRenderer(
      FailingContext(kindValue: PreferredBackendKind), SiwinRenderBackend()
    )
    check not renderer.supportsDedicatedRenderThread()
    expect ValueError:
      renderer.useDedicatedRenderThread()
    check not renderer.backendState.dedicatedRender

  test "dedicated rendering does not fall back to window-bound OpenGL":
    when UseOpenGlFallback and (UseMetalBackend or UseVulkanBackend):
      let
        context = FailingContext(kindValue: PreferredBackendKind)
        renderer = newFigRenderer(context, SiwinRenderBackend())
      var renders = newRenders()
      expect ValueError:
        figrender.renderFrame(
          renderer, renders, vec2(64, 64), allowOpenGlFallback = false
        )
      check renderer.ctx == context
    else:
      skip()

proc delayedFrame(window: Window): Frame =
  var token: Frame
  window.eventsHandler.onRender = proc(e: RenderEvent) =
    token = e.frame
    token.delay()
  window.redraw()
  doAssert not window.serviceRender()
  window.eventsHandler.onRender = nil
  token

suite "Siwin delayed frames":
  test "an empty or failed draw cancels the frame":
    let window = Window()
    let renderer = newFigRenderer(
      FailingContext(kindValue: rbSoftware), SiwinRenderBackend(dedicatedRender: true)
    )
    var nodes = newRenders()
    let empty = window.delayedFrame()
    check not renderer.renderDelayedFrame(empty, nodes, vec2(0, 64))
    check not empty.finish()
    check not window.serviceRender()
    check not window.hasRenderFrame()

    let failed = window.delayedFrame()
    expect ValueError:
      renderer.renderDelayedFrame(failed, nodes, vec2(64, 64))
    check not failed.finish()
    check not window.serviceRender()
    check not window.hasRenderFrame()

  test "a replaced frame cannot finish a newer draw":
    let window = Window()
    let renderer = newFigRenderer(
      FailingContext(kindValue: rbSoftware), SiwinRenderBackend(dedicatedRender: true)
    )
    let old = window.delayedFrame()
    let current = window.delayedFrame()
    check not renderer.endFrame(old)
    check renderer.endFrame(current)
    check not renderer.endFrame(current)
    check window.serviceRender()
    check not window.serviceRender()

when defined(macosx) and not defined(ios) and (UseMetalBackend or UseVulkanBackend):
  import figdraw/renderfragments

  type ResizeJob = object
    renderer: FigRenderer[SiwinRenderBackend]
    frame: Frame
    size: Vec2
    accepted: bool

  proc drawResize(job: ptr ResizeJob) {.thread.} =
    # Only the worker touches the detached renderer until joinThread.
    {.cast(gcsafe).}:
      var scene = newRenderFragments()
      job.accepted = job.renderer.renderDelayedFrame(job.frame, scene, job.size)

  test "a Cocoa resize consumes a worker frame before returning":
    let window = newSiwinWindow(size = ivec2(320, 240), title = "FigDraw resize")
    defer:
      window.eventsHandler = WindowEventsHandler()
      window.close()
    var job = ResizeJob(
      renderer: newFigRenderer(atlasSize = 192, backendState = SiwinRenderBackend())
    )
    job.renderer.setupBackend(window)
    if not job.renderer.supportsDedicatedRenderThread():
      skip()
    else:
      let target = job.renderer.presentationTarget()
      job.renderer.useDedicatedRenderThread()
      let workerJob = addr job
      var thread: Thread[ptr ResizeJob]
      var started = false
      window.rendersResizeSynchronously = true
      window.eventsHandler.onRender = proc(e: RenderEvent) =
        if e.frame.renderingResize and not started:
          target.updatePresentationTarget(e.window)
          workerJob.size = e.window.logicalSize()
          workerJob.frame = e.frame
          workerJob.frame.delay()
          started = true
          createThread(thread, drawResize, workerJob)
      window.size = ivec2(400, 280)
      require started
      let consumed = not window.hasRenderFrame()
      joinThread(thread)
      check consumed
      check job.accepted
      check not job.frame.finish()
      check job.renderer.takeDeferredPresent().isEmpty()
      job.renderer.finishPendingFrames()
