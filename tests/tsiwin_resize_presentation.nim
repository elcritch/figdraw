import std/unittest

import chroma
import figdraw/commons
import figdraw/fignodes
import figdraw/figrender
import figdraw/windowing/siwinshim

when defined(macosx) and (UseMetalBackend or UseVulkanBackend):
  import darwin/app_kit/nsview
  import darwin/core_graphics/cggeometry
  import darwin/foundation/nsstring
  import darwin/objc/runtime
  import darwin/quartz_core/calayer

  when UseMetalBackend:
    import std/importutils
    import metalx/objc_owned
    from metalx/metal import MTLDrawable

    proc objc_initWeak(location: ptr pointer, value: pointer): pointer {.importc, cdecl.}
    proc objc_loadWeak(location: ptr pointer): pointer {.importc, cdecl.}
    proc objc_destroyWeak(location: ptr pointer) {.importc, cdecl.}

  proc layerContentsPlacement(
    view: NSView
  ): NSInteger {.objc: "layerContentsPlacement".}

  proc backgroundColor(layer: CALayer): pointer {.objc: "backgroundColor".}
  proc contentsGravity(layer: CALayer): NSString {.objc: "contentsGravity".}
  proc colorComponentCount(
    color: pointer
  ): csize_t {.importc: "CGColorGetNumberOfComponents".}

  proc colorComponents(
    color: pointer
  ): ptr UncheckedArray[CGFloat] {.importc: "CGColorGetComponents".}

  const LayerContentsPlacementTopLeft = 11.NSInteger
  var kCAGravityTopLeft {.importc.}: NSString

  proc checkLayerPolicy(renderer: FigRenderer[SiwinRenderBackend], window: Window) =
    let handle =
      when UseMetalBackend:
        renderer.backendState.metalLayer
      else:
        renderer.backendState.vulkanMetalLayer
    let layer = cast[CALayer](handle.layer)

    check handle.hostView.layerContentsPlacement() == LayerContentsPlacementTopLeft
    check layer.contentsGravity() == kCAGravityTopLeft

    var renders = newRenders()
    let expected = color(0.16'f32, 0.31'f32, 0.47'f32, 1.0'f32)
    renderer.beginFrame()
    renderer.renderFrame(renders, window.logicalSize(), clearColor = expected)
    renderer.endFrame()

    let background = layer.backgroundColor()
    check not background.isNil
    check background.colorComponentCount() == 4
    let components = background.colorComponents()
    check abs(components[0].float32 - expected.r) < 0.001'f32
    check abs(components[1].float32 - expected.g) < 0.001'f32
    check abs(components[2].float32 - expected.b) < 0.001'f32
    check abs(components[3].float32 - expected.a) < 0.001'f32

when defined(macosx) and UseMetalBackend and UseOpenGlFallback:
  import std/parseutils
  import darwin/app_kit/nsopengl
  import opengl

  proc clearCurrentContext(
    context: typedesc[NSOpenGLContext]
  ) {.objc: "clearCurrentContext".}

  type FailingMetalContext = ref object of BackendContext

  method kind(ctx: FailingMetalContext): RendererBackendKind =
    rbMetal

  method beginFrame(
      ctx: FailingMetalContext, frameSize: Vec2, clearMain: bool, clearMainColor: Color
  ) =
    raise newException(ValueError, "Metal frame failed")

suite "siwin resize presentation":
  when defined(macosx) and UseMetalBackend:
    test "dropping a deferred presentation releases its drawable":
      privateAccess(SiwinDeferredPresent)
      var weakDrawable: pointer
      withAutoreleasePool:
        # An NSObject is sufficient to check retain/release ownership. The
        # deferred presentation is discarded without sending Metal messages.
        let drawable = NSObject.alloc().init()
        discard objc_initWeak(addr weakDrawable, cast[pointer](drawable))
        defer:
          objc_destroyWeak(addr weakDrawable)
        block:
          var present: SiwinDeferredPresent
          present.drawable.resetRetained(cast[MTLDrawable](drawable))
          check not present.isEmpty()
        check objc_loadWeak(addr weakDrawable).isNil

  when defined(macosx) and UseMetalBackend and UseOpenGlFallback:
    test "offscreen Metal failure without a current OpenGL context":
      NSOpenGLContext.clearCurrentContext()
      let context = FailingMetalContext()
      let renderer = newFigRenderer(context)
      var renders = newRenders()
      try:
        renderer.renderFrame(renders, vec2(64, 64))
        fail()
      except ValueError as exc:
        check exc.msg == "Metal frame failed. OpenGL fallback needs a current context"
      check renderer.ctx == context

  test "keeps the last Metal frame unscaled and fills exposed space":
    when defined(macosx) and (UseMetalBackend or UseVulkanBackend):
      let
        renderer = newFigRenderer(atlasSize = 192, backendState = SiwinRenderBackend())
        window = newSiwinWindow(
          size = ivec2(320, 220), title = "figdraw resize presentation test"
        )
      try:
        check not backendSupportsDedicatedRenderThread(rbOpenGL)
        check not renderer.supportsDedicatedRenderThread()
        renderer.setupBackend(window)
        check renderer.supportsDedicatedRenderThread()
        let target = renderer.presentationTarget()
        target.updatePresentationTarget(window)
        renderer.checkLayerPolicy(window)
        renderer.useDedicatedRenderThread()
        check renderer.backendState.dedicatedRender
        check renderer.backendState.window.isNil
      finally:
        if window.opened:
          window.close()
    else:
      skip()

  test "Metal presentation skips the hidden siwin surface flush":
    when defined(macosx) and UseMetalBackend and UseOpenGlFallback:
      if runtimeForceOpenGlRequested():
        skip()
      else:
        let
          renderer =
            newFigRenderer(atlasSize = 192, backendState = SiwinRenderBackend())
          popupRenderer =
            newFigRenderer(atlasSize = 192, backendState = SiwinRenderBackend())
          window = newSiwinWindow(
            size = ivec2(320, 220), title = "figdraw hidden surface flush test"
          )
          popup = newSiwinPopupWindow(
            window, PopupPlacement(anchorRectSize: ivec2(1, 1), size: ivec2(80, 40))
          )
        try:
          require window of WindowCocoaOpengl
          require popup of WindowCocoaSoftwareRendering
          let glWindow = WindowCocoaOpengl(window)
          check glWindow.openglPresentEnabled
          renderer.setupBackend(window)
          popupRenderer.setupBackend(popup)
          require renderer.backendKind() == rbMetal
          check not glWindow.openglPresentEnabled
          check not WindowCocoaSoftwareRendering(popup).softwarePresentEnabled
        finally:
          if popup.opened:
            popup.close()
          if window.opened:
            window.close()
    else:
      skip()

  test "OpenGL fallback re-enables the siwin surface flush":
    when defined(macosx) and UseMetalBackend and UseOpenGlFallback:
      if runtimeForceOpenGlRequested():
        skip()
      else:
        let
          renderer =
            newFigRenderer(atlasSize = 192, backendState = SiwinRenderBackend())
          window = newSiwinWindow(
            size = ivec2(320, 220), title = "figdraw OpenGL fallback test"
          )
        try:
          require window of WindowCocoaOpengl
          let glWindow = WindowCocoaOpengl(window)
          renderer.setupBackend(window)
          require renderer.backendKind() == rbMetal
          check not glWindow.openglPresentEnabled
          window.firstStep()
          glWindow.makeCurrent()
          let glsl = cast[cstring](glGetString(GL_SHADING_LANGUAGE_VERSION))
          var version: float
          # macOS CI can provide only a legacy software OpenGL context.
          if glsl.isNil or parseFloat($glsl, version) == 0 or version < 3.30:
            skip()
          else:
            # Siwin leaves the context unbound while Metal presents.
            NSOpenGLContext.clearCurrentContext()
            renderer.ctx = FailingMetalContext()
            var renders = newRenders()
            renderer.beginFrame()
            renderer.renderFrame(renders, window.logicalSize())
            renderer.endFrame()
            check renderer.backendKind() == rbOpenGL
            check glWindow.openglPresentEnabled
        finally:
          if window.opened:
            window.close()
    else:
      skip()
