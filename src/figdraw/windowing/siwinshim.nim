import std/[os, strutils]
import pkg/chroma
import vmath

import siwin/[window as siWindow, windowOpengl as siWindowOpengl]
import siwin/platforms

import ../commons
import ../fignodes
import ../figrender
import ../renderfragments

const UseSiwinOpenGL = not (UseMetalBackend or UseVulkanBackend)
const NeedSiwinOpenGLContext = UseSiwinOpenGL or UseOpenGlFallback

when defined(macosx):
  when defined(ios):
    when not UseMetalBackend or UseOpenGlFallback:
      {.error: "FigDraw on iOS requires Metal without OpenGL fallback".}
    import siwin/windowMetal
    import siwin/platforms/uikit as siUIKit
  else:
    import std/math
    import darwin/app_kit/[nscolor, nsview, nswindow]
    import darwin/objc/runtime
    import siwin/platforms/cocoa/window as siCocoaWindow
  when UseMetalBackend or UseVulkanBackend:
    import ./siwinmetal as siwinmetal
  when UseMetalBackend:
    import std/isolation
    import metalx/objc_owned
when defined(linux) or defined(bsd):
  import siwin/platforms/x11/window as siX11Window
  import siwin/platforms/wayland/window as siWaylandWindow
  when UseVulkanBackend:
    import std/importutils
    privateAccess siWaylandWindow.WindowWayland
    when UseOpenGlFallback:
      import siwin/platforms/x11/glx as siX11Glx
      import siwin/platforms/x11/windowOpengl as siX11OpenGlWindow
      import siwin/platforms/x11/x11api as siX11Api
      import siwin/platforms/wayland/egl as siWaylandEgl
      from siwin/platforms/wayland/protocol import Wl_surface, commit
      import siwin/platforms/wayland/windowOpengl as siWaylandOpenGlWindow
when defined(windows) and UseVulkanBackend:
  import std/importutils
  import siwin/platforms/winapi/window as siWinapiWindow
  import siwin/platforms/winapi/winapi as siWinapi
  when UseOpenGlFallback:
    import siwin/platforms/winapi/windowOpengl as siWinapiOpenGl
  privateAccess siWinapiWindow.WindowWinapiObj

  proc nativeWin32InstanceHandle(): pointer =
    cast[pointer](siWinapi.hInstance)

  proc nativeWin32WindowHandle(window: siWinapiWindow.WindowWinapi): pointer =
    cast[pointer](window.handle)

when UseVulkanBackend:
  import siwin/windowVulkan as siWindowVulkan
  import ../vulkan/vulkan_context

when NeedSiwinOpenGLContext:
  import figdraw/utils/glutils

export siWindow, siWindowOpengl, vmath
when defined(linux) or defined(bsd):
  type
    LayerSurfaceLayer* = siWaylandWindow.LayerSurfaceLayer
    LayerSurfaceAnchor* = siWaylandWindow.LayerSurfaceAnchor
    LayerSurfaceKeyboardMode* = siWaylandWindow.LayerSurfaceKeyboardMode
    LayerSurfaceMargins* = siWaylandWindow.LayerSurfaceMargins
    LayerSurfaceConfig* = siWaylandWindow.LayerSurfaceConfig

when defined(ios):
  export siUIKit
elif defined(macosx):
  export siCocoaWindow

proc siwinBackendName*(): string =
  backendName(PreferredBackendKind)

proc siwinBackendName*[BackendState](renderer: FigRenderer[BackendState]): string =
  renderer.backendName()

var siwinGlobalsShared {.threadvar.}: SiwinGlobals

proc sharedSiwinGlobals*(): SiwinGlobals =
  if siwinGlobalsShared.isNil:
    siwinGlobalsShared = newSiwinGlobals()
  siwinGlobalsShared

proc siwinWindowTitle*(suffix = "Siwin RenderList"): string =
  "figdraw: " & siwinBackendName() & " + " & suffix

proc siwinDisplayServerName*(window: Window): string =
  when defined(linux) or defined(bsd):
    if window of siX11Window.WindowX11:
      "x11"
    elif window of siWaylandWindow.WindowWayland:
      "wayland"
    else:
      "unknown"
  else:
    ""

when UseVulkanBackend and (defined(linux) or defined(bsd)):
  proc nativeWaylandDisplayHandle(window: siWaylandWindow.WindowWayland): pointer =
    window.globals.display.raw

  proc nativeWaylandSurfaceHandle(window: siWaylandWindow.WindowWayland): pointer =
    cast[pointer](window.surface.proxy.raw)

proc siwinWindowTitle*[BackendState](
    renderer: FigRenderer[BackendState], window: Window, suffix = "Siwin RenderList"
): string =
  let backend = renderer.backendName()
  let display = window.siwinDisplayServerName()
  when defined(linux) or defined(bsd):
    "figdraw: " & backend & " + " & display & " + " & suffix
  else:
    "figdraw: " & backend & " + " & suffix

func usesOpenGlWindowForVulkanFallback*(platform: Platform, forceOpenGl: bool): bool =
  ## A forced OpenGL backend uses Siwin's OpenGL window directly. Vulkan builds
  ## retain the native window handles and create a fallback context only after
  ## Vulkan releases presentation.
  discard platform
  if forceOpenGl:
    return true
  false

proc newSiwinWindow*(
    size: IVec2,
    fullscreen = false,
    title = "FigDraw",
    vsync = true,
    msaa = 0'i32,
    resizable = true,
    frameless = false,
    transparent = false,
): Window =
  when NeedSiwinOpenGLContext:
    configureSoftwareOpenGl()
  when UseVulkanBackend:
    let forceOpenGl = runtimeForceOpenGlRequested()
    let useOpenGlWindow =
      usesOpenGlWindowForVulkanFallback(defaultPreferedPlatform(), forceOpenGl)
  let window =
    when defined(ios):
      newMetalWindow(
        sharedSiwinGlobals(), size = size, title = title, transparent = transparent
      )
    elif defined(macosx):
      when UseVulkanBackend:
        if useOpenGlWindow:
          newOpenglWindowCocoa(
            size = size,
            title = title,
            vsync = vsync,
            msaa = msaa,
            resizable = resizable,
            frameless = frameless,
            transparent = transparent,
          )
        else:
          # Vulkan presents through CAMetalLayer. Avoid NSOpenGLView here because
          # siwin swaps GL buffers after onRender callbacks, which can blank the
          # Metal subview during live resize.
          newMetalWindowCocoa(
            size = size,
            title = title,
            resizable = resizable,
            frameless = frameless,
            transparent = transparent,
          )
      elif UseMetalBackend and not NeedSiwinOpenGLContext:
        newMetalWindowCocoa(
          size = size,
          title = title,
          resizable = resizable,
          frameless = frameless,
          transparent = transparent,
        )
      else:
        newOpenglWindowCocoa(
          size = size,
          title = title,
          vsync = vsync,
          msaa = msaa,
          resizable = resizable,
          frameless = frameless,
          transparent = transparent,
        )
    else:
      when UseMetalBackend and not NeedSiwinOpenGLContext:
        {.error: "siwinshim: Metal backend requires macOS".}
      else:
        let globals = sharedSiwinGlobals()
        when UseVulkanBackend:
          if useOpenGlWindow:
            newOpenglWindow(
              globals,
              size = size,
              title = title,
              vsync = vsync,
              resizable = resizable,
              frameless = frameless,
              transparent = transparent,
            )
          else:
            # Keep Siwin from owning a GL context while Vulkan is active.
            # setupBackend retains the handles needed to attach one on failure.
            newSoftwareRenderingWindow(
              globals,
              size = size,
              title = title,
              resizable = resizable,
              frameless = frameless,
              transparent = transparent,
            )
        else:
          newOpenglWindow(
            globals,
            size = size,
            title = title,
            vsync = vsync,
            resizable = resizable,
            frameless = frameless,
            transparent = transparent,
          )
  when NeedSiwinOpenGLContext:
    when UseVulkanBackend:
      if useOpenGlWindow:
        startOpenGL(openglVersion)
        window.makeCurrent()
    else:
      startOpenGL(openglVersion)
      window.makeCurrent()
  if fullscreen:
    window.fullscreen = true
  result = window

when defined(linux) or defined(bsd):
  proc newSiwinLayerSurfaceWindow*(
      size: IVec2,
      title = "FigDraw Layer Surface",
      screen = -1'i32,
      config: LayerSurfaceConfig,
      transparent = false,
  ): Window =
    ## Creates an OpenGL Wayland layer-shell surface.
    ##
    ## Prefer the renderer-taking overload when the window must use FigDraw's
    ## selected Vulkan or OpenGL backend.
    when NeedSiwinOpenGLContext:
      configureSoftwareOpenGl()
    result = siWindowOpengl.newOpenglLayerSurfaceWindow(
      sharedSiwinGlobals(),
      size = size,
      title = title,
      screen = screen,
      config = config,
      transparent = transparent,
    )
    when NeedSiwinOpenGLContext:
      startOpenGL(openglVersion)
      result.makeCurrent()

  proc newSiwinLayerSurfaceWindow*(
      renderer: FigRenderer,
      size: IVec2,
      title = "FigDraw Layer Surface",
      screen = -1'i32,
      config: LayerSurfaceConfig,
      transparent = false,
  ): Window =
    ## Creates a renderer-specific Wayland layer-shell surface.
    ##
    ## Vulkan renderers provide their instance to Siwin so it can create a native
    ## Vulkan surface. OpenGL renderers use Siwin's EGL-backed OpenGL window.
    let
      globals = sharedSiwinGlobals()
      forceOpenGl = runtimeForceOpenGlRequested() or renderer.forceOpenGlByEnv()

    when UseVulkanBackend:
      if not forceOpenGl and renderer.backendKind() == rbVulkan:
        let vkCtx = renderer.ctx.VulkanContext
        vkCtx.setInstanceSurfaceHint(presentTargetWayland)
        vkCtx.ensureInstance()
        return siWindowVulkan.newVulkanLayerSurfaceWindow(
          globals,
          vkCtx.instanceHandle(),
          size = size,
          title = title,
          screen = screen,
          config = config,
          transparent = transparent,
        )

    when NeedSiwinOpenGLContext:
      configureSoftwareOpenGl()
      result = siWindowOpengl.newOpenglLayerSurfaceWindow(
        globals,
        size = size,
        title = title,
        screen = screen,
        config = config,
        transparent = transparent,
      )
      startOpenGL(openglVersion)
      result.makeCurrent()
    else:
      raise SiwinPlatformSupportDefect.newException(
        "The selected FigDraw backend cannot create an OpenGL layer surface"
      )

proc newSiwinWindow*[BackendState](
    renderer: FigRenderer[BackendState],
    size: IVec2,
    fullscreen = false,
    title = "FigDraw",
    vsync = true,
    msaa = 0'i32,
    resizable = true,
    frameless = false,
    transparent = false,
): Window =
  ## Compatibility overload. Prefer creating a window first, then renderer.
  let forceOpenGl = runtimeForceOpenGlRequested() or renderer.forceOpenGlByEnv()
  when UseVulkanBackend:
    if not forceOpenGl and renderer.backendKind() == rbVulkan:
      when defined(macosx) or defined(windows):
        return newSiwinWindow(
          size = size,
          fullscreen = fullscreen,
          title = title,
          vsync = vsync,
          msaa = msaa,
          resizable = resizable,
          frameless = frameless,
          transparent = transparent,
        )
      else:
        let
          vkCtx = renderer.ctx.VulkanContext
          globals = sharedSiwinGlobals()
        when defined(linux) or defined(bsd):
          case defaultPreferedPlatform()
          of Platform.wayland:
            vkCtx.setInstanceSurfaceHint(presentTargetWayland)
          of Platform.x11:
            vkCtx.setInstanceSurfaceHint(presentTargetXlib)
          else:
            discard
        elif defined(windows):
          vkCtx.setInstanceSurfaceHint(presentTargetWin32)
        vkCtx.ensureInstance()
        result = siWindowVulkan.newVulkanWindow(
          globals,
          vkCtx.instanceHandle(),
          size = size,
          title = title,
          resizable = resizable,
          fullscreen = fullscreen,
          frameless = frameless,
          transparent = transparent,
        )
        if fullscreen:
          result.fullscreen = true
        return

  discard renderer
  result = newSiwinWindow(
    size = size,
    fullscreen = fullscreen,
    title = title,
    vsync = vsync,
    msaa = msaa,
    resizable = resizable,
    frameless = frameless,
    transparent = transparent,
  )

proc newSiwinPopupWindow*(
    parent: Window, placement: PopupPlacement, transparent = true, grab = true
): Window =
  ## Creates a popup using the producer's shared Siwin globals.
  siWindow.newPopupWindow(sharedSiwinGlobals(), parent, placement, transparent, grab)

proc backingSize*(window: Window): IVec2 =
  when defined(macosx) and not defined(ios):
    let contentView = cast[NSView](WindowCocoa(window).nativeViewHandle())
    let backing = contentView.convertRectToBacking(contentView.bounds())
    ivec2(
      max(0'i32, ceil(backing.size.width).int32),
      max(0'i32, ceil(backing.size.height).int32),
    )
  else:
    window.size

proc inputUsesBackingPixels*(window: Window): bool =
  when defined(macosx):
    not window.isNil
  elif defined(linux) or defined(bsd):
    window of siX11Window.WindowX11 or window of siWaylandWindow.WindowWayland
  else:
    false

proc logicalSize*(window: Window): Vec2 =
  if window.isNil:
    return vec2(0.0'f32, 0.0'f32)
  if window.inputUsesBackingPixels():
    return vec2(window.backingSize()).descaled()
  vec2(window.size)

proc contentScale*(window: Window): float32 =
  when defined(ios):
    window.uiScale()
  elif defined(macosx):
    let contentView = cast[NSView](WindowCocoa(window).nativeViewHandle())
    let bounds = contentView.bounds()
    if bounds.size.width <= 0:
      return 1.0
    let backing = contentView.convertRectToBacking(bounds)
    (backing.size.width / bounds.size.width).float32
  elif defined(linux) or defined(bsd):
    let backendScale = window.uiScale()
    let scale = if backendScale > 0: backendScale else: 1.0
    scale
  else:
    1.0

proc inputDeviceScale*(window: Window): float32 =
  if window.isNil:
    return 1.0'f32
  let scale = window.contentScale()
  if scale > 0.0'f32:
    return scale
  1.0'f32

proc configureUiScale*(window: Window, envVar = "HDI"): bool =
  ## Returns true when scale should track contentScale (auto mode).
  let hdiEnv = getEnv(envVar)
  result = hdiEnv.len == 0
  if result:
    setFigUiScale window.contentScale()
  else:
    setFigUiScale hdiEnv.parseFloat()

proc refreshUiScale*(window: Window, autoScale: bool) =
  if autoScale:
    setFigUiScale window.contentScale()

proc presentNow*(window: Window) =
  when defined(macosx) and not defined(ios):
    if window of WindowCocoaOpengl:
      let glWindow = WindowCocoaOpengl(window)
      if glWindow.openglPresentEnabled:
        glWindow.swapBuffers()
  else:
    discard window

when (UseMetalBackend or UseVulkanBackend) and defined(macosx):
  type MetalLayerHandle* = siwinmetal.SiwinMetalLayerHandle

  proc attachMetalLayer*(
      window: Window,
      device: siwinmetal.MTLDevice,
      pixelFormat: siwinmetal.MTLPixelFormat = siwinmetal.MTLPixelFormatBGRA8Unorm,
      presentsWithTransaction = false,
  ): MetalLayerHandle =
    ## Use the backing layer of the UIKit view or add a Metal host to AppKit.
    let sz = window.backingSize()
    when defined(ios):
      let native = WindowUIKit(window).nativeMetalLayer()
    else:
      let native = WindowCocoa(window).nativeWindowHandle()
    result = siwinmetal.attachMetalLayerToWindowPtr(
      native, sz.x, sz.y, device, pixelFormat, presentsWithTransaction
    )

  proc updateMetalLayer*(handle: MetalLayerHandle, window: Window) =
    ## Updates layer frame + drawable size (call on resize/redraw).
    let sz = window.backingSize()
    siwinmetal.updateMetalLayer(handle, sz.x, sz.y)

  proc setOpaque*(handle: MetalLayerHandle, opaque: bool) =
    ## Controls CAMetalLayer opacity without exposing Objective-C details.
    siwinmetal.setOpaque(handle, opaque)

when UseVulkanBackend and UseOpenGlFallback and (defined(linux) or defined(bsd)):
  type
    SiwinOpenGlFallbackKind = enum
      sogfX11
      sogfWayland

    SiwinOpenGlFallbackState = ref SiwinOpenGlFallbackStateObj
    SiwinOpenGlFallbackStateObj = object
      window {.cursor.}: Window
      initialized: bool
      case kind: SiwinOpenGlFallbackKind
      of sogfX11:
        x11Display: siX11Api.PDisplay
        x11Drawable: siX11Api.Drawable
        x11Context: siX11Glx.GlxContext
      of sogfWayland:
        waylandNativeDisplay: pointer
        waylandNativeSurface: pointer
        waylandDisplay: siWaylandEgl.EglDisplay
        waylandSurface: Wl_surface
        waylandContext: siWaylandEgl.OpenglContext
        waylandSize: IVec2

  proc `=destroy`(state: var SiwinOpenGlFallbackStateObj) =
    try:
      case state.kind
      of sogfX11:
        if state.initialized and not state.x11Display.isNil:
          state.x11Display.destroy(state.x11Context)
      of sogfWayland:
        if state.initialized and not state.waylandDisplay.isNil:
          discard state.waylandDisplay.eglMakeCurrent(nil, nil, nil)
          state.waylandContext.destroy()
    except Exception:
      discard

type
  SiwinRenderBackend* = object
    ## Opaque per-window backend state used by siwin + FigDraw integration.
    window* {.cursor.}: Window
      ## Borrowed from the caller, which must keep the window alive while using
      ## the renderer. Window callbacks may therefore own the renderer safely.
    dedicatedRender*: bool
    presentationReady: bool
    resizeClearColor: Color
    resizeClearColorSet: bool
    when defined(windows) and UseVulkanBackend and UseOpenGlFallback:
      pendingOpenGlFallbackReason*: string
    when UseVulkanBackend and UseOpenGlFallback and
        (defined(linux) or defined(bsd) or defined(windows)):
      when defined(windows):
        openGlFallback: siWinapiOpenGl.WinapiOpenGlFallback
      else:
        openGlFallback: SiwinOpenGlFallbackState
      openGlFallbackReady: bool
      openGlFallbackError: string
    when UseMetalBackend and defined(macosx):
      metalLayer*: MetalLayerHandle
    when UseVulkanBackend and defined(macosx):
      vulkanMetalLayer*: MetalLayerHandle

  SiwinPresentationTarget* = object
    ## Main-thread-owned presentation state for a renderer that encodes frames
    ## on another thread. The renderer retains its own copy of the Metal layer;
    ## this value exists so the window host can keep its geometry current and
    ## present deferred frames.
    when UseMetalBackend and defined(macosx):
      metalLayer*: MetalLayerHandle
    when UseVulkanBackend and defined(macosx):
      vulkanMetalLayer*: MetalLayerHandle

  SiwinDeferredPresent* = object
    ## A rendered frame whose GPU work has finished but which has not been
    ## presented yet. It may move to the window's thread, which presents it with
    ## `presentWithTransaction`. Dropping it discards the frame.
    when UseMetalBackend and defined(macosx):
      drawable: ObjcOwned[MTLDrawable]

when defined(macosx) and not defined(ios):
  proc setOpaque(window: NSWindow, opaque: BOOL) {.objc: "setOpaque:".}

  proc presentsThroughMetalLayer(renderer: FigRenderer[SiwinRenderBackend]): bool =
    ## Whether a CAMetalLayer, rather than the siwin window surface, shows frames.
    if renderer.ctx.isNil:
      return false
    case renderer.backendKind()
    of rbMetal:
      when UseMetalBackend:
        return not renderer.backendState.metalLayer.layer.isNil
    of rbVulkan:
      when UseVulkanBackend:
        return not renderer.backendState.vulkanMetalLayer.layer.isNil
    of rbOpenGL, rbSoftware:
      discard

proc syncWindowSurfacePresentation(
    renderer: FigRenderer[SiwinRenderBackend], window: Window
) =
  ## Siwin flushes its OpenGL or software surface after each render. That
  ## surface is hidden beneath an active CAMetalLayer, so skip the platform-thread
  ## GL makeCurrent/flush (or bitmap present) until an OpenGL fallback needs it.
  when defined(macosx) and not defined(ios):
    if window.isNil:
      return
    let enabled = not renderer.presentsThroughMetalLayer()
    if window of WindowCocoaOpengl:
      WindowCocoaOpengl(window).setOpenglPresentEnabled(enabled)
    elif window of WindowCocoaSoftwareRendering:
      WindowCocoaSoftwareRendering(window).setSoftwarePresentEnabled(enabled)
  else:
    discard renderer
    discard window

proc syncResizeBackgroundColor(
    renderer: FigRenderer[SiwinRenderBackend], color: Color
) =
  if renderer.backendState.resizeClearColorSet and
      renderer.backendState.resizeClearColor == color:
    return

  when defined(macosx):
    when UseMetalBackend:
      let handle = renderer.backendState.metalLayer
      if not handle.layer.isNil:
        handle.setResizeBackgroundColor(color.r, color.g, color.b, color.a)
    when UseVulkanBackend:
      let handle = renderer.backendState.vulkanMetalLayer
      if not handle.layer.isNil:
        handle.setResizeBackgroundColor(color.r, color.g, color.b, color.a)

  renderer.backendState.resizeClearColor = color
  renderer.backendState.resizeClearColorSet = true

proc configureTransparentPresentation*(
    renderer: FigRenderer[SiwinRenderBackend], window: Window
) =
  if window.isNil or not window.transparent:
    return
  when defined(macosx):
    when not defined(ios):
      if window of WindowCocoa:
        let nativeWindow = cast[NSWindow](WindowCocoa(window).nativeWindowHandle())
        if not nativeWindow.isNil:
          nativeWindow.setOpaque(false)
          nativeWindow.setBackgroundColor(NSColor.clearColor())
    when UseMetalBackend:
      if not renderer.backendState.metalLayer.layer.isNil:
        renderer.backendState.metalLayer.setOpaque(false)
    when UseVulkanBackend:
      if not renderer.backendState.vulkanMetalLayer.layer.isNil:
        renderer.backendState.vulkanMetalLayer.setOpaque(false)

when UseVulkanBackend and UseOpenGlFallback and (defined(linux) or defined(bsd)):
  proc prepareOpenGlFallback(
      renderer: FigRenderer[SiwinRenderBackend], window: Window
  ) =
    renderer.backendState.openGlFallback = nil
    renderer.backendState.openGlFallbackReady = false
    renderer.backendState.openGlFallbackError = ""

    if window of siX11OpenGlWindow.WindowX11Opengl or
        window of siWaylandOpenGlWindow.WindowWaylandOpengl:
      window.makeCurrent()
      renderer.backendState.openGlFallbackReady = true
      return

    if window of siX11Window.WindowX11:
      let
        fallback = SiwinOpenGlFallbackState(window: window, kind: sogfX11)
        x11Window = siX11Window.WindowX11(window)
        display = cast[siX11Api.PDisplay](x11Window.nativeDisplayHandle())
        drawable = siX11Api.Drawable(x11Window.nativeWindowHandle())
      renderer.backendState.openGlFallback = fallback
      fallback.x11Display = display
      fallback.x11Drawable = drawable
      renderer.backendState.openGlFallbackReady = true
      return

    if window of siWaylandWindow.WindowWayland:
      let
        fallback = SiwinOpenGlFallbackState(window: window, kind: sogfWayland)
        waylandWindow = siWaylandWindow.WindowWayland(window)
        nativeDisplay = waylandWindow.globals.display.raw
        nativeSurface = cast[pointer](waylandWindow.surface.proxy.raw)
        size = window.backingSize()
      renderer.backendState.openGlFallback = fallback
      if nativeDisplay.isNil or nativeSurface.isNil:
        raise newException(
          ValueError, "Wayland display or surface unavailable for OpenGL fallback"
        )

      fallback.waylandNativeDisplay = nativeDisplay
      fallback.waylandNativeSurface = nativeSurface
      fallback.waylandSurface = waylandWindow.surface
      fallback.waylandSize = ivec2(max(1'i32, size.x), max(1'i32, size.y))
      renderer.backendState.openGlFallbackReady = true
      return

    raise
      newException(ValueError, "Siwin window cannot host an OpenGL fallback context")

  proc activateOpenGlFallback(renderer: FigRenderer[SiwinRenderBackend]) =
    if not renderer.backendState.openGlFallbackReady:
      let detail =
        if renderer.backendState.openGlFallbackError.len > 0:
          ": " & renderer.backendState.openGlFallbackError
        else:
          ""
      raise newException(ValueError, "OpenGL fallback context is unavailable" & detail)

    let fallback = renderer.backendState.openGlFallback
    if fallback.isNil:
      renderer.backendState.window.makeCurrent()
      return

    case fallback.kind
    of sogfX11:
      let initializeOpenGl = not fallback.initialized
      if initializeOpenGl:
        var visualInfo = fallback.x11Display.getWindowVisualInfo(fallback.x11Drawable)
        fallback.x11Context = fallback.x11Display.newGlxContext(visualInfo.addr)
        fallback.initialized = true
      fallback.x11Display.makeCurrent(fallback.x11Drawable, fallback.x11Context)
      if siX11Glx.cGlxCurrentContext().isNil:
        raise newException(ValueError, "Failed to activate X11 OpenGL fallback")
      if initializeOpenGl:
        startOpenGL(openglVersion)
    of sogfWayland:
      let size = renderer.backendState.window.backingSize()
      let resized = ivec2(max(1'i32, size.x), max(1'i32, size.y))
      let initializeOpenGl = not fallback.initialized
      if initializeOpenGl:
        siWaylandEgl.initEgl(fallback.waylandNativeDisplay)
        fallback.waylandDisplay =
          siWaylandEgl.eglGetDisplay(fallback.waylandNativeDisplay)
        fallback.waylandContext = siWaylandEgl.newOpenglContext(
          fallback.waylandNativeSurface, resized.x, resized.y
        )
        fallback.waylandSize = resized
        fallback.initialized = true
      if resized != fallback.waylandSize:
        siWaylandEgl.wl_egl_window_resize(
          fallback.waylandContext.win, resized.x, resized.y, 0, 0
        )
        fallback.waylandSize = resized
      fallback.waylandContext.makeCurrent()
      if initializeOpenGl:
        startOpenGL(openglVersion)

  proc presentOpenGlFallback(renderer: FigRenderer[SiwinRenderBackend]) =
    let fallback = renderer.backendState.openGlFallback
    if fallback.isNil:
      return
    case fallback.kind
    of sogfX11:
      fallback.x11Display.glxSwapBuffers(fallback.x11Drawable)
    of sogfWayland:
      fallback.waylandContext.swapBuffers()
      fallback.waylandSurface.commit()

when UseVulkanBackend and UseOpenGlFallback and defined(windows):
  proc prepareOpenGlFallback(
      renderer: FigRenderer[SiwinRenderBackend], window: Window
  ) =
    renderer.backendState.openGlFallback = nil
    renderer.backendState.openGlFallbackReady = window of siWinapiWindow.WindowWinapi
    renderer.backendState.openGlFallbackError = ""
    if not renderer.backendState.openGlFallbackReady:
      raise newException(ValueError, "Siwin window cannot host a Win32 OpenGL context")
    if window of siWinapiWindow.WindowWinapiSoftwareRendering:
      siWinapiWindow.WindowWinapiSoftwareRendering(window).setSoftwarePresentEnabled(
        false
      )

  proc activateOpenGlFallback(renderer: FigRenderer[SiwinRenderBackend]) =
    if not renderer.backendState.openGlFallbackReady:
      raise newException(
        ValueError,
        "OpenGL fallback context is unavailable: " &
          renderer.backendState.openGlFallbackError,
      )
    let window = renderer.backendState.window
    if window of siWinapiOpenGl.WindowWinapiOpengl:
      window.makeCurrent()
    else:
      let initializeOpenGl = renderer.backendState.openGlFallback.isNil
      if initializeOpenGl:
        renderer.backendState.openGlFallback =
          siWinapiOpenGl.newWinapiOpenGlFallback(siWinapiWindow.WindowWinapi(window))
      renderer.backendState.openGlFallback.makeCurrent()
      if initializeOpenGl:
        startOpenGL(openglVersion)

  proc presentOpenGlFallback(renderer: FigRenderer[SiwinRenderBackend]) =
    if not renderer.backendState.openGlFallback.isNil:
      renderer.backendState.openGlFallback.swapBuffers()

when UseVulkanBackend and UseOpenGlFallback and
    (defined(linux) or defined(bsd) or defined(windows)):
  proc usePreparedOpenGlFallback(
      renderer: FigRenderer[SiwinRenderBackend], reason: string
  ) =
    let oldKind = renderer.backendKind()
    if oldKind == rbOpenGL:
      return
    when UseVulkanBackend:
      if oldKind == rbVulkan and not renderer.ctx.isNil:
        try:
          renderer.ctx.VulkanContext.releaseBackendResources()
        except CatchableError as exc:
          raise newException(
            ValueError,
            "Vulkan failed (" & reason &
              "), and its presentation resources could not be released (" & exc.msg & ")",
          )
    renderer.activateOpenGlFallback()
    renderer.useOpenGlFallback(reason)
    renderer.backendState.presentationReady = true

proc presentationTarget*(
    renderer: FigRenderer[SiwinRenderBackend]
): SiwinPresentationTarget =
  when UseMetalBackend and defined(macosx):
    result.metalLayer = renderer.backendState.metalLayer
  when UseVulkanBackend and defined(macosx):
    result.vulkanMetalLayer = renderer.backendState.vulkanMetalLayer

proc updatePresentationTarget*(target: SiwinPresentationTarget, window: Window) =
  ## Update the native layer from the thread which owns the window. Rendering
  ## may subsequently acquire its drawable and encode commands elsewhere.
  when UseMetalBackend and defined(macosx):
    if not target.metalLayer.layer.isNil and not window.isNil:
      target.metalLayer.updateMetalLayer(window)
  when UseVulkanBackend and defined(macosx):
    if not target.vulkanMetalLayer.layer.isNil and not window.isNil:
      target.vulkanMetalLayer.updateMetalLayer(window)

when UseMetalBackend and defined(macosx):
  proc newMetalDisplayLink*(
      renderer: FigRenderer[SiwinRenderBackend],
      callback: MetalDisplayLinkCallback,
      paused = false,
  ): MetalDisplayLink =
    ## Create a display link for the renderer's Metal layer on the calling
    ## thread. Every later frame must render inside
    ## `renderer.ctx.withMetalDrawable(update.drawable)`; Core Animation
    ## forbids the layer's `nextDrawable` from then on, so the renderer
    ## rejects other frames with UnpacedFrameError. Returns nil unless the renderer
    ## presents through a Metal layer on an OS that provides `CAMetalDisplayLink`.
    if renderer.isNil or renderer.ctx.isNil or not metalDisplayLinkSupported():
      return nil
    let layer = renderer.backendState.metalLayer.layer
    if layer.isNil or not renderer.ctx.requireSuppliedDrawables():
      return nil
    try:
      result = newMetalDisplayLink(layer, callback, paused)
    finally:
      if result.isNil:
        discard renderer.ctx.requireSuppliedDrawables(required = false)

proc deferNextPresent*(renderer: FigRenderer[SiwinRenderBackend]) =
  ## Keeps the next frame for `takeDeferredPresent` instead of presenting it.
  ## Rendering returns once the GPU has finished that frame. Only Metal
  ## layers on macOS defer; other backends present the frame as usual.
  when UseMetalBackend and defined(macosx):
    if not renderer.isNil and not renderer.ctx.isNil:
      renderer.ctx.deferNextPresent()
  else:
    discard renderer

proc synchronizeNextPresent*(renderer: FigRenderer[SiwinRenderBackend]) =
  ## Prepares a resize frame for synchronized presentation. Metal hands its
  ## drawable to the window thread. On X11, Vulkan waits on the render thread
  ## before the window thread can acknowledge the resize.
  renderer.deferNextPresent()
  when (defined(linux) or defined(bsd)) and UseVulkanBackend:
    if not renderer.isNil and renderer.ctx of VulkanContext:
      VulkanContext(renderer.ctx).waitForNextX11Present()

proc takeDeferredPresent*(
    renderer: FigRenderer[SiwinRenderBackend]
): SiwinDeferredPresent =
  ## Returns the frame kept by `deferNextPresent`; it is empty when the backend
  ## presented the frame itself or had no drawable. Taking also cancels a
  ## request whose frame never ended.
  when UseMetalBackend and defined(macosx):
    if not renderer.isNil and not renderer.ctx.isNil:
      result.drawable = renderer.ctx.takeDeferredDrawable()
  else:
    discard renderer

proc isEmpty*(present: SiwinDeferredPresent): bool =
  when UseMetalBackend and defined(macosx): present.drawable.isNil else: true

proc presentWithTransaction*(
    target: SiwinPresentationTarget, present: sink SiwinDeferredPresent
) =
  ## Presents a deferred frame in the calling thread's current Core Animation
  ## transaction. Call it from the thread that owns the window. While AppKit
  ## resizes a window, the frame then appears together with its new size.
  when UseMetalBackend and defined(macosx):
    if not present.drawable.isNil:
      target.metalLayer.presentWithTransaction(present.drawable.borrow)
  else:
    discard target
    discard present

func backendSupportsDedicatedRenderThread*(kind: RendererBackendKind): bool =
  ## Whether this build can present this backend from a dedicated thread.
  case kind
  of rbMetal:
    when UseMetalBackend and defined(macosx): true else: false
  of rbVulkan:
    when UseVulkanBackend: true else: false
  of rbOpenGL:
    false
  of rbSoftware:
    false

proc supportsDedicatedRenderThread*(renderer: FigRenderer[SiwinRenderBackend]): bool =
  ## Whether the configured presentation backend can be detached from its
  ## native window. OpenGL remains bound to the window and platform thread.
  if renderer.isNil or renderer.ctx.isNil or not renderer.backendState.presentationReady:
    return false
  if not backendSupportsDedicatedRenderThread(renderer.backendKind()):
    return false
  case renderer.backendKind()
  of rbMetal:
    when UseMetalBackend and defined(macosx):
      return not renderer.backendState.metalLayer.layer.isNil
    else:
      discard
  of rbVulkan:
    when UseVulkanBackend:
      when defined(macosx):
        return not renderer.backendState.vulkanMetalLayer.layer.isNil
      else:
        return true
    else:
      discard
  of rbOpenGL:
    discard
  of rbSoftware:
    discard

proc useDedicatedRenderThread*(renderer: FigRenderer[SiwinRenderBackend]) =
  ## Marks this renderer as owned by a dedicated render thread after the window
  ## thread has attached and configured its presentation target. Do not retain
  ## the native window across the ownership boundary: its lifetime remains on
  ## the platform thread.
  if not renderer.supportsDedicatedRenderThread():
    raise newException(
      ValueError, "the active siwin backend cannot render on a dedicated thread"
    )
  when UseVulkanBackend and UseOpenGlFallback and
      (defined(linux) or defined(bsd) or defined(windows)):
    renderer.backendState.openGlFallback = nil
    renderer.backendState.openGlFallbackReady = false
  renderer.backendState.dedicatedRender = true
  renderer.backendState.window = nil

when UseVulkanBackend:
  proc maybeInjectVulkanAttachmentFailure() =
    when defined(vulkanCrashTest):
      raise newException(
        ValueError, "Vulkan attachment failure injected by -d:vulkanCrashTest"
      )

proc activateRendererContext(renderer: FigRenderer[SiwinRenderBackend]) =
  when NeedSiwinOpenGLContext:
    when UseVulkanBackend and UseOpenGlFallback and
        (defined(linux) or defined(bsd) or defined(windows)):
      renderer.activateOpenGlFallback()
    else:
      renderer.backendState.window.makeCurrent()

proc setupBackend*(renderer: FigRenderer, window: Window) =
  ## One-time backend hookup between a siwin window and FigDraw renderer.
  ## The caller owns `window` and keeps it alive until rendering and renderer
  ## cleanup finish. Dedicated rendering clears this borrow before transfer.
  renderer.backendState.window = window
  renderer.contextActivation = activateRendererContext
  renderer.backendState.dedicatedRender = false
  renderer.backendState.presentationReady = false
  renderer.backendState.resizeClearColorSet = false
  when UseVulkanBackend and UseOpenGlFallback and
      (defined(linux) or defined(bsd) or defined(windows)):
    renderer.backendState.openGlFallback = nil
    renderer.backendState.openGlFallbackReady = false
    renderer.backendState.openGlFallbackError = ""
  renderer.configureTransparentPresentation(window)
  when defined(windows) and UseVulkanBackend and UseOpenGlFallback:
    if renderer.ctx.isNil:
      renderer.prepareOpenGlFallback(window)
      renderer.usePreparedOpenGlFallback(
        renderer.backendState.pendingOpenGlFallbackReason
      )
      renderer.backendState.pendingOpenGlFallbackReason = ""
      return
  when UseOpenGlFallback and (UseMetalBackend or UseVulkanBackend):
    if renderer.forceOpenGlByEnv():
      when defined(windows) and UseVulkanBackend:
        renderer.prepareOpenGlFallback(window)
        renderer.usePreparedOpenGlFallback("OpenGL requested by environment")
      else:
        when NeedSiwinOpenGLContext:
          window.makeCurrent()
        when UseVulkanBackend and (defined(linux) or defined(bsd) or defined(windows)):
          renderer.backendState.openGlFallbackReady = true
        try:
          # Prefer switching immediately so setup-time backend queries/title reflect
          # the forced backend. If context is not fully ready yet, beginFrame() will
          # retry.
          discard renderer.applyRuntimeBackendOverride()
        except CatchableError:
          # Defer actual backend swap to beginFrame(). Wayland OpenGL contexts can
          # still require the first render-cycle entry.
          return
  when UseMetalBackend and defined(macosx):
    if renderer.backendKind() == rbMetal:
      try:
        renderer.backendState.metalLayer =
          attachMetalLayer(window, renderer.ctx.metalDevice())
        renderer.ctx.setPresentLayer(renderer.backendState.metalLayer.layer)
        renderer.backendState.presentationReady = true
      except CatchableError as exc:
        when UseOpenGlFallback:
          renderer.useOpenGlFallback(exc.msg)
        else:
          raise exc
  when UseVulkanBackend:
    if renderer.backendKind() == rbVulkan:
      when UseOpenGlFallback and (defined(linux) or defined(bsd) or defined(windows)):
        try:
          renderer.prepareOpenGlFallback(window)
        except CatchableError as exc:
          renderer.backendState.openGlFallback = nil
          renderer.backendState.openGlFallbackReady = false
          renderer.backendState.openGlFallbackError = exc.msg
      try:
        maybeInjectVulkanAttachmentFailure()
        let vkCtx = renderer.ctx.VulkanContext
        var hasPresentTarget = false
        when defined(macosx):
          let device = siwinmetal.MTLCreateSystemDefaultDevice()
          if device.isNil:
            raise newException(ValueError, "Failed to create Metal device for Vulkan")
          renderer.backendState.vulkanMetalLayer =
            attachMetalLayer(window, device, presentsWithTransaction = false)
          vkCtx.setPresentMetalLayer(renderer.backendState.vulkanMetalLayer.layer)
          hasPresentTarget = true
        elif defined(linux) or defined(bsd):
          let surface = cast[uint64](window.vulkanSurface())
          if window of siX11Window.WindowX11SoftwareRendering:
            siX11Window.WindowX11SoftwareRendering(window).setSoftwarePresentEnabled(
              false
            )
          if window of siWaylandWindow.WindowWaylandSoftwareRendering:
            siWaylandWindow.WindowWaylandSoftwareRendering(window).softwarePresentEnabled =
              false
          if surface != 0:
            if window of siWaylandWindow.WindowWayland:
              vkCtx.setExternalSurface(
                surface, presentTargetWayland, ownedByContext = true
              )
              hasPresentTarget = true
            else:
              vkCtx.setExternalSurface(
                surface, presentTargetXlib, ownedByContext = true
              )
              hasPresentTarget = true
        elif defined(windows):
          let surface = cast[uint64](window.vulkanSurface())
          if window of siWinapiWindow.WindowWinapiSoftwareRendering:
            let softwareWindow = siWinapiWindow.WindowWinapiSoftwareRendering(window)
            # Older Siwin revisions always BitBlt the software buffer.
            when compiles(softwareWindow.setSoftwarePresentEnabled(false)):
              softwareWindow.setSoftwarePresentEnabled(false)
          if surface != 0:
            vkCtx.setExternalSurface(surface, presentTargetWin32, ownedByContext = true)
            hasPresentTarget = true
          elif window of siWinapiWindow.WindowWinapi:
            # Windows created without a Vulkan instance have no Siwin surface.
            # Present directly to the native window instead.
            vkCtx.setPresentWin32Target(
              nativeWin32InstanceHandle(),
              nativeWin32WindowHandle(siWinapiWindow.WindowWinapi(window)),
            )
            hasPresentTarget = true
        when defined(linux) or defined(bsd):
          if surface == 0 and window of siX11Window.WindowX11:
            let x11Window = siX11Window.WindowX11(window)
            vkCtx.setPresentXlibTarget(
              x11Window.nativeDisplayHandle(), x11Window.nativeWindowHandle()
            )
            hasPresentTarget = true
          elif surface == 0 and window of siWaylandWindow.WindowWayland:
            let waylandWindow = siWaylandWindow.WindowWayland(window)
            vkCtx.setPresentWaylandTarget(
              waylandWindow.nativeWaylandDisplayHandle(),
              waylandWindow.nativeWaylandSurfaceHandle(),
            )
            hasPresentTarget = true
        if not hasPresentTarget:
          raise newException(
            ValueError,
            "Vulkan present target unavailable for this siwin window (Wayland/X11 mismatch)",
          )
        renderer.backendState.presentationReady = true
      except CatchableError as exc:
        when UseOpenGlFallback:
          when defined(linux) or defined(bsd) or defined(windows):
            renderer.usePreparedOpenGlFallback(exc.msg)
          else:
            renderer.useOpenGlFallback(exc.msg)
        else:
          raise exc
  renderer.configureTransparentPresentation(window)
  renderer.syncWindowSurfacePresentation(window)
  renderer.syncResizeBackgroundColor(if window.transparent: clearColor else: whiteColor)

proc beginFrame*(renderer: FigRenderer[SiwinRenderBackend]) =
  ## Per-frame pre-render backend maintenance.
  when UseOpenGlFallback and (UseMetalBackend or UseVulkanBackend):
    if renderer.forceOpenGlByEnv() and renderer.backendKind() != rbOpenGL:
      when defined(windows) and UseVulkanBackend:
        renderer.usePreparedOpenGlFallback("OpenGL requested by environment")
      else:
        when NeedSiwinOpenGLContext:
          renderer.backendState.window.makeCurrent()
        discard renderer.applyRuntimeBackendOverride()
  if not renderer.backendState.dedicatedRender:
    # Re-enable siwin's surface flush if the renderer has fallen back to OpenGL.
    renderer.syncWindowSurfacePresentation(renderer.backendState.window)
  when UseMetalBackend and defined(macosx):
    if not renderer.backendState.dedicatedRender and renderer.backendKind() == rbMetal:
      let window = renderer.backendState.window
      renderer.backendState.metalLayer.updateMetalLayer(window)
  when UseVulkanBackend and defined(macosx):
    if not renderer.backendState.dedicatedRender and renderer.backendKind() == rbVulkan:
      let window = renderer.backendState.window
      renderer.backendState.vulkanMetalLayer.updateMetalLayer(window)
  when NeedSiwinOpenGLContext:
    if renderer.backendKind() == rbOpenGL:
      when UseVulkanBackend and UseOpenGlFallback and
          (defined(linux) or defined(bsd) or defined(windows)):
        renderer.activateOpenGlFallback()
      else:
        renderer.backendState.window.makeCurrent()

proc endFrame*(renderer: FigRenderer[SiwinRenderBackend]) =
  ## Siwin OpenGL windows swap after onRender. A fallback context attached to
  ## a Vulkan/software window must be presented explicitly.
  when UseVulkanBackend and UseOpenGlFallback and
      (defined(linux) or defined(bsd) or defined(windows)):
    if renderer.backendKind() == rbOpenGL:
      renderer.presentOpenGlFallback()
  else:
    discard

when UseMetalBackend and defined(macosx):
  type MetalResizeFrame = object
    layer: ObjcOwned[siwinmetal.CAMetalLayer]
    frame: SiwinDeferredPresent

  proc `=destroy`(value: var MetalResizeFrame) {.gcsafe, raises: [].} =
    # These destructors only call the Objective-C runtime to release retains.
    {.cast(gcsafe), cast(raises: []).}:
      `=destroy`(value.frame.drawable)
      `=destroy`(value.layer)

  proc presentResizeFrame(value: var MetalResizeFrame) {.nimcall.} =
    MetalLayerHandle(layer: value.layer.borrow()).presentWithTransaction(
      value.frame.drawable.borrow()
    )

proc endFrame*(
    renderer: FigRenderer[SiwinRenderBackend], frame: Frame
): bool {.discardable.} =
  ## Finish a delayed Siwin frame. For a resize, call `synchronizeNextPresent`
  ## before drawing. Siwin accepts at most one reply for the current frame.
  renderer.endFrame()
  when UseMetalBackend and defined(macosx):
    if frame.renderingResize and renderer.backendKind() == rbMetal:
      let present = renderer.takeDeferredPresent()
      if present.isEmpty():
        frame.cancel()
        return false
      let payload = MetalResizeFrame(
        layer: fromBorrowed(renderer.backendState.metalLayer.layer), frame: present
      )
      return frame.finish(newFramePresentation(isolate(payload), presentResizeFrame))
  frame.finish()

proc renderFrameImpl[Input: RenderInput](
    renderer: FigRenderer[SiwinRenderBackend],
    nodes: var Input,
    frameSize: Vec2,
    clearMain = true,
    clearColor: Color = whiteColor,
) =
  ## Renders a frame and uses its clear color for uncovered resize areas.
  if clearMain:
    if renderer.backendState.dedicatedRender:
      renderer.backendState.resizeClearColor = clearColor
      renderer.backendState.resizeClearColorSet = true
    else:
      renderer.syncResizeBackgroundColor(clearColor)
  when UseVulkanBackend and UseOpenGlFallback and
      (defined(linux) or defined(bsd) or defined(windows)):
    try:
      figrender.renderFrame(
        renderer,
        nodes,
        frameSize,
        clearMain = clearMain,
        clearColor = clearColor,
        allowOpenGlFallback = false,
      )
    except CatchableError as exc:
      if renderer.backendKind() == rbOpenGL or renderer.backendState.dedicatedRender:
        raise
      renderer.usePreparedOpenGlFallback(exc.msg)
      figrender.renderFrame(
        renderer,
        nodes,
        frameSize,
        clearMain = clearMain,
        clearColor = clearColor,
        allowOpenGlFallback = false,
      )
  else:
    let fallbackAllowed = not renderer.backendState.dedicatedRender
    let wasOpenGl = renderer.backendKind() == rbOpenGL
    figrender.renderFrame(
      renderer,
      nodes,
      frameSize,
      clearMain = clearMain,
      clearColor = clearColor,
      allowOpenGlFallback = fallbackAllowed,
    )
    if fallbackAllowed and not wasOpenGl and renderer.backendKind() == rbOpenGL:
      # The frame fell back to OpenGL; siwin must flush it after onRender.
      renderer.syncWindowSurfacePresentation(renderer.backendState.window)

proc renderFrame*(
    renderer: FigRenderer[SiwinRenderBackend],
    nodes: var Renders,
    frameSize: Vec2,
    clearMain = true,
    clearColor: Color = whiteColor,
) =
  renderer.renderFrameImpl(nodes, frameSize, clearMain, clearColor)

proc renderFrame*(
    renderer: FigRenderer[SiwinRenderBackend],
    nodes: var RenderFragments,
    frameSize: Vec2,
    clearMain = true,
    clearColor: Color = whiteColor,
) =
  renderer.renderFrameImpl(nodes, frameSize, clearMain, clearColor)

proc renderDelayedFrame*[Input: RenderInput](
    renderer: FigRenderer[SiwinRenderBackend],
    frame: Frame,
    nodes: var Input,
    frameSize: Vec2,
    clearMain = true,
    clearColor: Color = whiteColor,
): bool {.discardable.} =
  ## Draw on the renderer's owning thread. Call `event.frame.delay()` before
  ## sending the frame and logical size to that thread. Returns whether Siwin
  ## accepted completion. A failed or empty draw releases a waiting resize.
  if frameSize.x <= 0 or frameSize.y <= 0:
    frame.cancel()
    return false

  try:
    renderer.beginFrame()
    if frame.renderingResize:
      renderer.synchronizeNextPresent()
    renderer.renderFrameImpl(nodes, frameSize, clearMain, clearColor)
    result = renderer.endFrame(frame)
  finally:
    if not result:
      frame.cancel()
      if frame.renderingResize:
        # A failed draw must not change how the next ordinary frame presents.
        when UseMetalBackend and defined(macosx):
          discard renderer.takeDeferredPresent()
        when UseVulkanBackend and (defined(linux) or defined(bsd)):
          if renderer.ctx of VulkanContext:
            VulkanContext(renderer.ctx).waitForNextX11Present(false)
