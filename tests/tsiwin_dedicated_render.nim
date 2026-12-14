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

when defined(macosx) and not defined(ios):
  when UseMetalBackend:
    import figdraw/metal/metal_context as metalContext
    import figdraw/renderfragments

    proc renderOnWorker(frame: Frame) {.thread.} =
      # The worker owns both the renderer and scene, as with ordinary renderFrame.
      {.cast(gcsafe).}:
        let renderer = newFigRenderer(
          metalContext.newContext(atlasSize = 192),
          SiwinRenderBackend(dedicatedRender: true),
        )
        var fragments = newRenderFragments()
        renderer.renderDelayedFrame(frame, fragments, vec2(64, 64))

  suite "macOS Siwin frame completion":
    when UseMetalBackend:
      test "Cocoa's render callback hands a frame to the Metal worker":
        let window = sharedSiwinGlobals().newSoftwareRenderingWindow(
            size = ivec2(64, 64), title = "FigDraw delayed frame test"
          )
        defer:
          window.close()
        var frame: Frame
        var callbacks = 0
        window.eventsHandler.onRender = proc(event: RenderEvent) =
          inc callbacks
          event.frame.delay()
          frame = event.frame

        window.firstStep(makeVisible = false)
        window.redraw()
        window.serviceWindow()
        check callbacks == 1
        check not window.takeReadyRenderFrame()

        var worker: Thread[Frame]
        createThread(worker, renderOnWorker, frame)
        joinThread(worker)

        check window.takeReadyRenderFrame()
        check not window.takeReadyRenderFrame()

    test "rendering failures and empty sizes cancel their frame tokens":
      let
        window = Window()
        renderer = newFigRenderer(
          FailingContext(kindValue: rbSoftware),
          SiwinRenderBackend(dedicatedRender: true),
        )
      var renders = newRenders()

      let failed = window.newRenderEvent()
      failed.frame.delay()
      window.sealRenderFrame()
      expect ValueError:
        renderer.renderDelayedFrame(failed.frame, renders, vec2(64, 64))
      failed.frame.finish()
      check not window.takeReadyRenderFrame()

      let empty = window.newRenderEvent()
      empty.frame.delay()
      window.sealRenderFrame()
      renderer.renderDelayedFrame(empty.frame, renders, vec2(0, 64))
      empty.frame.finish()
      check not window.takeReadyRenderFrame()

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
