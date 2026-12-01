## Open a PDF with the Siwin viewer.
## Run: nim r examples/siwin_pdf.nim path/to/file.pdf

when not defined(features.figdraw.pdf):
  when isMainModule:
    quit "Enable the Atlas pdf and siwin features to run this viewer."
else:
  import std/[math, os]
  import figdraw
  import figdraw/pdfs/pdf
  import figdraw/windowing

  const RunOnce {.booldefine: "figdraw.runOnce".} = false

  proc viewPdf(path: string) =
    let doc = openPdfDocument(path)
    var
      index = 0
      page = doc.renderPdfPage(index)
      detail = DefaultPdfPageLongEdge
      offset, lastSize, lastPointer: Vec2
      zoom = 1'f32
      dragging = false
      dirty = true
      running = true
      frames = 0
      scene = newRenders()

    let initialSize = ivec2(900, 800)
    let title = "PDF Viewer - " & path.extractFilename()
    when UseVulkanBackend:
      let renderer =
        newFigRenderer(atlasSize = 2048, backendState = SiwinRenderBackend())
      let window =
        newSiwinWindow(renderer, size = initialSize, title = title, vsync = true)
    else:
      let window = newSiwinWindow(size = initialSize, title = title, vsync = true)
      let renderer =
        newFigRenderer(atlasSize = 2048, backendState = SiwinRenderBackend())
    let autoScale = window.configureUiScale()
    when defined(linux) or defined(bsd):
      if window.siwinDisplayServerName() == "x11" and initialSize != initialSize.scaled():
        window.size = initialSize.scaled()
    renderer.setupBackend(window)

    proc pointerPosition(): Vec2 =
      if window.inputUsesBackingPixels():
        window.mouse.pos.descaled()
      else:
        window.mouse.pos

    proc requestRedraw() =
      dirty = true
      window.redraw()

    proc fit(size: Vec2) =
      let available = max(size - vec2(48), vec2(1))
      zoom = min(available.x / page.size.x, available.y / page.size.y)
      offset = (size - page.size * zoom) / 2
      requestRedraw()

    proc zoomAt(anchor: Vec2, factor: float32) =
      let next = clamp(zoom * factor, min(zoom, 0.01'f32), max(zoom, 32'f32))
      offset = anchor - (anchor - offset) * (next / zoom)
      zoom = next
      requestRedraw()

    proc changePage(delta: int) =
      let next = clamp(index + delta, 0, doc.pageCount - 1)
      if next != index:
        try:
          page = doc.renderPdfPage(next)
          index = next
          detail = DefaultPdfPageLongEdge
          fit(window.logicalSize())
        except PdfError as error:
          stderr.writeLine("Could not display page " & $(next + 1) & ": " & error.msg)

    proc redraw() =
      let size = window.logicalSize()
      if size.x <= 0 or size.y <= 0:
        return
      if size != lastSize:
        if lastSize == vec2(0):
          fit(size)
        else:
          offset += (size - lastSize) / 2
        lastSize = size
        dirty = true
      if dirty:
        let display = page.size * zoom
        let pixels = max(display.x, display.y).scaled()
        var next = detail
        while next < MaxPdfPageLongEdge and pixels > next.float32:
          next = min(MaxPdfPageLongEdge, next * 2)
        if next > detail:
          detail = next
          try:
            page = doc.renderPdfPage(index, longEdge = detail)
          except PdfError as error:
            stderr.writeLine(
              "Could not rebuild page at higher resolution: " & error.msg
            )
        var list: RenderList
        list.addRoot Fig(
          kind: nkRectangle,
          screenBox: rect(0, 0, size.x, size.y),
          fill: fill(rgba(225, 228, 232, 255)),
        )
        list.addPdfPage(rect(offset.x, offset.y, display.x, display.y), page)
        scene.setLayer(0.ZLevel, list)
        window.title = siwinWindowTitle(
          renderer, window, title & " | Page " & $(index + 1) & "/" & $doc.pageCount
        )
        dirty = false
      renderer.beginFrame()
      renderer.renderFrame(scene, size)
      renderer.endFrame()
      inc frames

    window.eventsHandler = WindowEventsHandler(
      onClose: proc(e: CloseEvent) =
        running = false,
      onResize: proc(e: ResizeEvent) =
        window.refreshUiScale(autoScale)
        requestRedraw(),
      onMouseButton: proc(e: MouseButtonEvent) =
        if e.button == MouseButton.left:
          dragging = e.pressed
          lastPointer = pointerPosition()
      ,
      onMouseMove: proc(e: MouseMoveEvent) =
        let point = pointerPosition()
        if dragging and MouseButton.left in window.mouse.pressed:
          offset += point - lastPointer
          requestRedraw()
        else:
          dragging = false
        lastPointer = point,
      onScroll: proc(e: ScrollEvent) =
        let direction =
          when defined(macosx):
            e.delta
          else:
            -e.delta
        zoomAt(pointerPosition(), exp(clamp(direction.float32 * 0.12'f32, -1, 1))),
      onKey: proc(e: KeyEvent) =
        if e.pressed:
          case e.key
          of Key.escape:
            window.close()
          of Key.pageUp, Key.left:
            changePage(-1)
          of Key.pageDown, Key.right:
            changePage(1)
          of Key.r, Key.home:
            fit(window.logicalSize())
          of Key.equal, Key.add:
            zoomAt(window.logicalSize() / 2, 1.2)
          of Key.minus, Key.subtract:
            zoomAt(window.logicalSize() / 2, 1 / 1.2)
          else:
            discard
      ,
      onRender: proc(e: RenderEvent) =
        redraw(),
    )
    window.firstStep()
    window.refreshUiScale(autoScale)
    window.redraw()
    try:
      while running and window.opened:
        window.step()
        if RunOnce and frames > 0:
          break
        sleep(8)
    finally:
      renderer.finishPendingFrames()
      window.close()

  when isMainModule:
    if paramCount() != 1:
      quit "Usage: siwin_pdf path/to/file.pdf"
    try:
      viewPdf(paramStr(1))
    except PdfError as error:
      quit error.msg
