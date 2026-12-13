## Run from the repository root with tools/ios-simulator.sh.
import std/[math, times, unicode]
import figdraw
import figdraw/windowing

static:
  doAssert UseMetalBackend and not UseOpenGlFallback

proc scene(
    size: Vec2,
    face: TypefaceId,
    time, bodySize: float32,
    paused, editing: bool,
    title: string,
): Renders =
  let
    nodes = newRenders()
    z = 0.ZLevel
    center = size * 0.5'f32
    unit = min(size.x * 0.39'f32, size.y * 0.29'f32)
    root = nodes.addRoot(
      z,
      Fig(
        kind: nkRectangle,
        screenBox: rect(0, 0, size.x, size.y),
        fill: linear(rgba(18, 24, 55, 255), rgba(8, 10, 25, 255), fgaY),
      ),
    )

  proc circle(p: Vec2, r: float32, paint: Fill, stroke = RenderStroke()) =
    nodes.addChild(
      z,
      root,
      Fig(
        kind: nkRectangle,
        screenBox: rect(p.x - r, p.y - r, r * 2, r * 2),
        corners: [r, r, r, r],
        fill: paint,
        stroke: stroke,
      ),
    )

  proc label(text: string, y, fontSize: float32, color: ColorRGBA) =
    let
      h = fontSize * 1.5'f32
      layout = typeset(
        rect(0, 0, size.x, h),
        [span(face.fontWithSize(fontSize), color, text)],
        hAlign = Center,
        vAlign = Middle,
        minContent = false,
        wrap = false,
      )
    nodes.addChild(
      z,
      root,
      Fig(kind: nkText, screenBox: rect(0, y - h / 2, size.x, h), textLayout: layout),
    )

  let colors =
    [rgba(255, 131, 98, 255), rgba(104, 232, 214, 255), rgba(166, 152, 255, 255)]
  for i, color in colors:
    let
      r = unit * (0.46'f32 + i.float32 * 0.27'f32)
      angle = time * (1.3'f32 - 0.41'f32 * i.float32) + 2.2'f32 * i.float32
      dot = unit * (0.046'f32 + 0.014'f32 * i.float32)
    circle(
      center, r, clearColor, RenderStroke(weight: 1, fill: rgba(165, 186, 239, 64))
    )
    for j in countdown(20, 0):
      let
        a = angle - 0.066'f32 * j.float32
        p = center + vec2(cos(a), sin(a)) * r
        t = 1 - j.float32 / 21
      var tint = color
      tint.a = uint8(255 * t * t)
      circle(p, dot * (if j == 0: 1'f32 else: 0.45'f32 * t), tint)
  for i in countdown(5, 1):
    circle(center, unit * (0.21'f32 + 0.03'f32 * i.float32), rgba(255, 160, 70, 10))
  circle(
    center,
    unit * 0.20'f32,
    linear(rgba(255, 231, 153, 255), rgba(255, 118, 79, 255), fgaY),
  )

  let small = size.y < 550
  let
    heading =
      if editing:
        title & "|"
      elif title.len > 0:
        title
      else:
        "FigDraw"
    titleSize =
      min(if small: 28'f32 else: 40'f32, (size.x - 32) / heading.runeLen.float32)
  label(heading, size.y * 0.155'f32, titleSize, rgba(247, 248, 255, 255))
  if not small:
    label(
      if editing: "Return to finish" else: "Siwin   /   UIKit   /   Metal",
      size.y * 0.155'f32 + 43,
      bodySize,
      rgba(159, 177, 219, 255),
    )
  label(
    if paused: "Tap to play" else: "Tap to pause",
    size.y * 0.86'f32,
    bodySize,
    colors[1],
  )
  if not small and not editing:
    label(
      "Tap the title to edit",
      size.y * 0.86'f32 + max(30.0'f32, bodySize * 1.4'f32),
      bodySize * 0.88'f32,
      rgba(159, 177, 219, 255),
    )
  nodes

var renderer: FigRenderer[SiwinRenderBackend]

proc sceneChanged(event: UIKitSceneEvent) =
  if event == UIKitSceneEvent.didEnterBackground and renderer != nil:
    # Siwin has paused its display link. Drain the last submitted Metal frame
    # before UIKit restricts GPU access, even if the scene stays connected.
    renderer.finishPendingFrames()

proc connect() =
  registerStaticTypeface("Ubuntu", "../../data/Ubuntu.ttf")
  let
    window = newSiwinWindow(size = ivec2(0, 0))
    autoScale = window.configureUiScale()
    face = loadTypeface("system-ui", ["Ubuntu"])
  renderer = newFigRenderer(atlasSize = 1024, backendState = SiwinRenderBackend())
  renderer.setupBackend(window)
  echo "Orbits display ",
    window.logicalSize(),
    " points at ",
    figUiScale(),
    "x, backing ",
    window.backingSize(),
    " pixels, text hinting ",
    textHinting(),
    ", Body size ",
    preferredBodyFontSize()
  var
    bodySize = preferredBodyFontSize()
    elapsed = 0'f32
    paused = false
    editing = false
    title = "FigDraw"
  window.separateTouch = true
  window.eventsHandler = WindowEventsHandler(
    onResize: proc(e: ResizeEvent) =
      e.window.refreshUiScale(autoScale)
      e.window.redraw(),
    onTouch: proc(e: TouchEvent) =
      if e.pressed:
        if e.touch.pos.y < e.window.backingSize().y.float32 * 0.23'f32:
          editing = e.window.setTextInputActive(true)
        elif editing:
          e.window.setTextInputActive(false)
          editing = false
        else:
          paused = not paused
        e.window.redraw()
    ,
    onKey: proc(e: KeyEvent) =
      if e.pressed:
        if editing:
          case e.key
          of Key.enter, Key.escape:
            e.window.setTextInputActive(false)
            editing = false
          of Key.backspace:
            if title.len > 0:
              title.setLen(title.len - title.lastRune(title.high)[1])
          else:
            discard
        elif e.key == Key.space and not e.repeated:
          paused = not paused
    ,
    onTextInputState: proc(e: AnyWindowEvent): TextInputState =
      TextInputState(valid: true, text: title),
    onTextInput: proc(e: TextInputEvent) =
      if editing and e.kind == textInputCommit:
        title = (title & e.text).runeSubStr(0, 18)
    ,
    onTick: proc(e: TickEvent) =
      let preferredSize = preferredBodyFontSize()
      if preferredSize != bodySize:
        bodySize = preferredSize
        e.window.redraw()
      if not paused:
        elapsed += e.deltaTime.inMicroseconds.float32 / 1_000_000
        e.window.redraw()
    ,
    onRender: proc(e: RenderEvent) =
      let size = e.window.logicalSize()
      var nodes = scene(size, face, elapsed, bodySize, paused, editing, title)
      renderer.beginFrame()
      renderer.renderFrame(nodes, size)
      renderer.endFrame(),
    onClose: proc(e: CloseEvent) =
      renderer.finishPendingFrames()
      renderer = nil,
  )

when isMainModule:
  runUIKitApp(connect, sceneChanged)
