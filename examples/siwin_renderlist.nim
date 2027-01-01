import std/times
import std/strutils
when not defined(emscripten):
  import std/os
import chronicles

import figdraw
import figdraw/windowing

logScope:
  scope = "siwin_renderlist"

const RunOnce {.booldefine: "figdraw.runOnce".}: bool = false

proc makeRenderTree*(w, h: float32): Renders =
  result = newRenders()

  let rootIdx = result.addRoot(
    0.ZLevel,
    Fig(
      kind: nkRectangle,
      childCount: 0,
      screenBox: rect(0, 0, w, h),
      fill: rgba(255, 255, 255, 255),
    ),
  )

  result.addChild(
    0.ZLevel,
    rootIdx,
    Fig(
      kind: nkRectangle,
      childCount: 0,
      corners: [10'u16, 20'u16, 30'u16, 40'u16],
      screenBox: rect(60, 60, 220, 140),
      fill: rgba(220, 40, 40, 255),
      stroke: RenderStroke(weight: 5.0, fill: rgba(0, 0, 0, 255)),
    ),
  )
  result.addChild(
    0.ZLevel,
    rootIdx,
    Fig(
      kind: nkRectangle,
      childCount: 0,
      screenBox: rect(320, 120, 220, 140),
      fill: linear(
        rgba(24, 128, 72, 255),
        rgba(40, 180, 90, 255),
        rgba(54, 206, 170, 255),
        axis = fgaX,
        midPos = 140'u8,
      ),
      shadows: [
        RenderShadow(
          style: DropShadow,
          blur: 10,
          spread: 10,
          x: 10,
          y: 10,
          fill: rgba(0, 0, 0, 55).color,
        ),
        RenderShadow(),
        RenderShadow(),
        RenderShadow(),
      ],
    ),
  )
  result.addChild(
    0.ZLevel,
    rootIdx,
    Fig(
      kind: nkRectangle,
      childCount: 0,
      screenBox: rect(180, 300, 220, 140),
      fill: rgba(60, 90, 220, 255),
      shadows: [
        RenderShadow(
          style: InnerShadow,
          blur: 12,
          spread: 0,
          x: -6,
          y: -6,
          fill: linear(rgba(25, 25, 25, 90), rgba(65, 65, 65, 175), axis = fgaDiagTLBR),
        ),
        RenderShadow(
          style: InnerShadow,
          blur: 12,
          spread: 0,
          x: 6,
          y: 6,
          fill: linear(
            rgba(255, 255, 255, 255), rgba(205, 205, 205, 115), axis = fgaDiagTLBR
          ),
        ),
        RenderShadow(),
        RenderShadow(),
      ],
    ),
  )
  result.addChild(
    0.ZLevel,
    rootIdx,
    Fig(
      kind: nkRectangle,
      childCount: 0,
      screenBox: rect(580, 60, 160, 100),
      fill: rgba(238, 140, 30, 255),
      corners: [80'u16, 80'u16, 80'u16, 80'u16],
      cornerRadiiY: [50'u16, 50'u16, 50'u16, 50'u16],
      flags: {NfEllipticalCorners},
      stroke: RenderStroke(weight: 4.0, fill: rgba(90, 45, 0, 255)),
    ),
  )
  result.addChild(
    0.ZLevel,
    rootIdx,
    Fig(
      kind: nkRectangle,
      childCount: 0,
      screenBox: rect(480, 330, 240, 140),
      fill: rgba(150, 75, 210, 255),
      corners: [90'u16, 36'u16, 70'u16, 24'u16],
      cornerRadiiY: [24'u16, 60'u16, 18'u16, 54'u16],
      flags: {NfEllipticalCorners},
      stroke: RenderStroke(weight: 4.0, fill: rgba(55, 20, 90, 255)),
    ),
  )

when isMainModule:
  var app_running = true

  let title = siwinWindowTitle("Siwin RenderList")
  let size = ivec2(800, 600)
  when UseVulkanBackend:
    let renderer = newFigRenderer(atlasSize = 192, backendState = SiwinRenderBackend())
    let appWindow = newSiwinWindow(renderer, size = size, title = title, vsync = true)
  else:
    let appWindow = newSiwinWindow(size = size, title = title, vsync = true)
    let renderer = newFigRenderer(atlasSize = 192, backendState = SiwinRenderBackend())
  let useAutoScale = appWindow.configureUiScale()
  when defined(linux) or defined(bsd):
    if appWindow.siwinDisplayServerName() == "x11" and size != size.scaled():
      appWindow.size = size.scaled()
  var frames = 0
  var fpsFrames = 0
  var fpsStart = epochTime()
  renderer.setupBackend(appWindow)
  when defined(macosx) and not defined(ios):
    appWindow.rendersResizeSynchronously = renderer.backendKind() == rbMetal
  appWindow.title = siwinWindowTitle(renderer, appWindow, "Siwin RenderList")

  info "Siwin renderlist startup",
    backend = renderer.backendName().toLowerAscii(),
    windowW = appWindow.backingSize().x,
    windowH = appWindow.backingSize().y,
    logicalW = appWindow.logicalSize().x,
    logicalH = appWindow.logicalSize().y,
    scale = appWindow.contentScale()

  var renders = makeRenderTree(0.0'f32, 0.0'f32)
  var lastSize = vec2(0.0'f32, 0.0'f32)
  var redrawCount = 0

  proc redraw(event: RenderEvent) =
    inc redrawCount
    let sz = appWindow.logicalSize()
    if sz != lastSize:
      lastSize = sz
      renders = makeRenderTree(sz.x, sz.y)
    if redrawCount <= 3 or (redrawCount mod 240) == 0:
      debug "redraw start", redraw = redrawCount, width = sz.x, height = sz.y
    if event.window.renderingResize:
      let frame = event.frame
      frame.delay()
      renderer.renderDelayedFrame(frame, renders, sz)
    else:
      renderer.beginFrame()
      renderer.renderFrame(renders, sz)
      renderer.endFrame()
    if redrawCount <= 3 or (redrawCount mod 240) == 0:
      debug "redraw end", redraw = redrawCount

  appWindow.eventsHandler = WindowEventsHandler(
    onClose: proc(e: CloseEvent) =
      info "Close requested"
      app_running = false,
    onResize: proc(e: ResizeEvent) =
      appWindow.refreshUiScale(useAutoScale)
      appWindow.redraw(),
    onKey: proc(e: KeyEvent) =
      if e.pressed and e.key == Key.escape:
        close(e.window)
    ,
    onRender: proc(e: RenderEvent) =
      redraw(e),
  )
  appWindow.firstStep()
  appWindow.refreshUiScale(useAutoScale)

  try:
    while app_running and appWindow.opened:
      appWindow.redraw()
      appWindow.step()

      inc frames
      inc fpsFrames
      let now = epochTime()
      let elapsed = now - fpsStart
      if elapsed >= 1.0:
        let fps = fpsFrames.float / elapsed
        info "Render loop heartbeat", fps = fps, frames = frames, redraws = redrawCount
        fpsFrames = 0
        fpsStart = now
      if RunOnce and frames >= 1:
        app_running = false
      else:
        when not defined(emscripten):
          sleep(16)
  finally:
    when not defined(emscripten):
      appWindow.close()
