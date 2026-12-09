## Surfaceless desktop OpenGL and texture export through EGL.

import std/[dynlib, locks, posix, strutils]
import pkg/opengl
import ../common/dmabuf
import ../utils/glutils
import ./textures

type
  EglDisplay = ptr object
  EglConfig = ptr object
  EglContext = ptr object
  EglImage = ptr object
  EglApi = object
    eglGetPlatformDisplay:
      proc(platform: cuint, native: pointer, attrs: ptr int): EglDisplay {.cdecl.}
    eglInitialize: proc(display: EglDisplay, major, minor: ptr cint): cuint {.cdecl.}
    eglQueryString: proc(display: EglDisplay, name: cint): cstring {.cdecl.}
    eglGetProcAddress: proc(name: cstring): pointer {.cdecl.}
    eglChooseConfig: proc(
      display: EglDisplay,
      attrs: ptr cint,
      configs: ptr EglConfig,
      capacity: cint,
      count: ptr cint,
    ): cuint {.cdecl.}
    eglBindAPI: proc(api: cuint): cuint {.cdecl.}
    eglQueryAPI: proc(): cuint {.cdecl.}
    eglCreateContext: proc(
      display: EglDisplay, config: EglConfig, share: EglContext, attrs: ptr cint
    ): EglContext {.cdecl.}
    eglDestroyContext: proc(display: EglDisplay, context: EglContext): cuint {.cdecl.}
    eglMakeCurrent: proc(
      display: EglDisplay, draw, read: pointer, context: EglContext
    ): cuint {.cdecl.}
    eglGetCurrentContext: proc(): EglContext {.cdecl.}
    eglCreateImage: proc(
      display: EglDisplay,
      context: EglContext,
      target: cuint,
      buffer: pointer,
      attrs: ptr int,
    ): EglImage {.cdecl.}
    eglDestroyImage: proc(display: EglDisplay, image: EglImage): cuint {.cdecl.}
    eglExportDMABUFImageQueryMESA: proc(
      display: EglDisplay,
      image: EglImage,
      fourcc, planes: ptr cint,
      modifier: ptr uint64,
    ): cuint {.cdecl.}
    eglExportDMABUFImageMESA: proc(
      display: EglDisplay, image: EglImage, fd, stride, offset: ptr cint
    ): cuint {.cdecl.}

  GlColorTarget = object
    framebuffer: GLuint
    texture: Texture

  GlDmabufTarget = object
    color: GlColorTarget
    image: EglImage
    storage: DmabufBuffer
    info: DmabufDescriptor

  EglDmabuf* = ref object
    context: EglContext
    drawTarget: GlColorTarget
    targets: array[2, GlDmabufTarget]
    targetIndex: int
    maxWidth, maxHeight: int32
    ready: bool

const
  EGL_NONE = 0x3038.cint
  EGL_EXTENSIONS = 0x3055.cint
  EGL_PLATFORM_SURFACELESS_MESA = 0x31DD.cuint
  EGL_OPENGL_API = 0x30A2.cuint
  EGL_OPENGL_BIT = 0x0008.cint
  EGL_RENDERABLE_TYPE = 0x3040.cint
  EGL_SURFACE_TYPE = 0x3033.cint
  EGL_PBUFFER_BIT = 0x0001.cint
  EGL_CONTEXT_MAJOR_VERSION = 0x3098.cint
  EGL_CONTEXT_MINOR_VERSION = 0x30FB.cint
  EGL_CONTEXT_OPENGL_PROFILE_MASK = 0x30FD.cint
  EGL_CONTEXT_OPENGL_CORE_PROFILE_BIT = 0x0001.cint
  EGL_GL_TEXTURE_2D = 0x30B1.cuint

var
  egl: EglApi
  display: EglDisplay
  eglLock: Lock

initLock(eglLock)

proc loadEgl() =
  withLock eglLock:
    if display != nil:
      return
    let library = loadLib("libEGL.so.1")
    if library == nil:
      raise newException(DmabufUnavailableError, "Could not load libEGL.so.1")
    var api: EglApi
    template loadCore(entry: untyped) =
      api.entry = cast[typeof(api.entry)](symAddr(library, astToStr(entry)))
      if api.entry == nil:
        raise newException(DmabufUnavailableError, "EGL is missing " & astToStr(entry))

    try:
      loadCore(eglGetPlatformDisplay)
      loadCore(eglInitialize)
      loadCore(eglQueryString)
      loadCore(eglGetProcAddress)
      loadCore(eglChooseConfig)
      loadCore(eglBindAPI)
      loadCore(eglQueryAPI)
      loadCore(eglCreateContext)
      loadCore(eglDestroyContext)
      loadCore(eglMakeCurrent)
      loadCore(eglGetCurrentContext)
      loadCore(eglCreateImage)
      loadCore(eglDestroyImage)
      api.eglExportDMABUFImageQueryMESA = cast[typeof(api.eglExportDMABUFImageQueryMESA)](api.eglGetProcAddress(
        "eglExportDMABUFImageQueryMESA"
      ))
      api.eglExportDMABUFImageMESA = cast[typeof(api.eglExportDMABUFImageMESA)](api.eglGetProcAddress(
        "eglExportDMABUFImageMESA"
      ))
      if api.eglExportDMABUFImageQueryMESA == nil or api.eglExportDMABUFImageMESA == nil:
        raise newException(DmabufUnavailableError, "EGL DMA-BUF export is unavailable")
      let headless = api.eglGetPlatformDisplay(EGL_PLATFORM_SURFACELESS_MESA, nil, nil)
      var major, minor: cint
      if headless == nil or api.eglInitialize(headless, major.addr, minor.addr) == 0:
        raise
          newException(DmabufUnavailableError, "Could not initialize surfaceless EGL")

      # EGLDisplay initialization is process-wide. Keep the loader and display
      # alive across context creation and destruction.
      egl = api
      display = headless
    except CatchableError:
      unloadLib(library)
      raise

proc activate*(state: EglDmabuf) =
  if state.context == nil:
    raise newException(ValueError, "OpenGL DMA-BUF context is closed")
  if egl.eglQueryAPI() != EGL_OPENGL_API and egl.eglBindAPI(EGL_OPENGL_API) == 0:
    raise newException(DmabufUnavailableError, "Could not bind the EGL OpenGL API")
  if egl.eglGetCurrentContext() != state.context and
      egl.eglMakeCurrent(display, nil, nil, state.context) == 0:
    raise newException(
      DmabufUnavailableError, "Could not activate the surfaceless OpenGL context"
    )

proc close*(state: EglDmabuf) =
  if state.context == nil:
    return
  for target in state.targets.mitems:
    if target.image != nil:
      discard egl.eglDestroyImage(display, target.image)
  let previousApi = egl.eglQueryAPI()
  if egl.eglBindAPI(EGL_OPENGL_API) != 0 and egl.eglGetCurrentContext() == state.context:
    discard egl.eglMakeCurrent(display, nil, nil, nil)
  discard egl.eglDestroyContext(display, state.context)
  discard egl.eglBindAPI(previousApi)
  state.context = nil
  state.targets = default(typeof(state.targets))
  state.drawTarget = default(GlColorTarget)
  state.ready = false

proc newEglDmabuf*(): EglDmabuf =
  loadEgl()
  let extensions = ($egl.eglQueryString(display, EGL_EXTENSIONS)).splitWhitespace()
  if "EGL_MESA_image_dma_buf_export" notin extensions or
      "EGL_KHR_gl_texture_2D_image" notin extensions:
    raise newException(
      DmabufUnavailableError, "EGL cannot export OpenGL textures as DMA-BUFs"
    )
  let configAttrs =
    [EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_RENDERABLE_TYPE, EGL_OPENGL_BIT, EGL_NONE]
  var config: EglConfig
  var count: cint
  if egl.eglChooseConfig(display, configAttrs[0].addr, config.addr, 1, count.addr) == 0 or
      count == 0:
    raise newException(
      DmabufUnavailableError, "No EGL desktop OpenGL configuration is available"
    )

  let previousApi = egl.eglQueryAPI()
  if egl.eglBindAPI(EGL_OPENGL_API) == 0:
    raise newException(DmabufUnavailableError, "Could not bind the EGL OpenGL API")
  var initialized = false
  defer:
    if not initialized:
      if result != nil:
        result.close()
      discard egl.eglBindAPI(previousApi)
  let contextAttrs = [
    EGL_CONTEXT_MAJOR_VERSION, 3.cint, EGL_CONTEXT_MINOR_VERSION, 3.cint,
    EGL_CONTEXT_OPENGL_PROFILE_MASK, EGL_CONTEXT_OPENGL_CORE_PROFILE_BIT, EGL_NONE,
  ]
  result =
    EglDmabuf(context: egl.eglCreateContext(display, config, nil, contextAttrs[0].addr))
  if result.context == nil:
    raise
      newException(DmabufUnavailableError, "Could not create an EGL OpenGL 3.3 context")
  try:
    result.activate()
    withLock eglLock:
      startOpenGL((3, 3))
    var textureLimit: GLint
    var viewportLimits: array[2, GLint]
    glGetIntegerv(GL_MAX_TEXTURE_SIZE, textureLimit.addr)
    glGetIntegerv(GL_MAX_VIEWPORT_DIMS, viewportLimits[0].addr)
    result.maxWidth = min(textureLimit, viewportLimits[0])
    result.maxHeight = min(textureLimit, viewportLimits[1])
    initialized = true
  except GLerror as error:
    raise newException(DmabufUnavailableError, "Could not initialize EGL OpenGL", error)

proc destroy(target: var GlColorTarget) =
  if target.framebuffer != 0:
    glDeleteFramebuffers(1, target.framebuffer.addr)
  if target.texture.textureId != 0:
    glDeleteTextures(1, target.texture.textureId.addr)
  target = default(GlColorTarget)

proc destroy(target: var GlDmabufTarget) =
  if target.image != nil:
    discard egl.eglDestroyImage(display, target.image)
  target.color.destroy()
  target = default(GlDmabufTarget)

proc initTarget(target: var GlColorTarget, width, height: int32) =
  target.texture = Texture(
    width: width,
    height: height,
    componentType: GL_UNSIGNED_BYTE,
    format: GL_RGBA,
    internalFormat: GL_RGBA8,
    minFilter: minNearest,
    magFilter: magNearest,
  )
  bindTextureData(target.texture.addr, nil)
  glGenFramebuffers(1, target.framebuffer.addr)
  glBindFramebuffer(GL_FRAMEBUFFER, target.framebuffer)
  glFramebufferTexture2D(
    GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, target.texture.textureId, 0
  )
  if glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE:
    raise newException(
      DmabufUnavailableError,
      "Could not create a framebuffer for OpenGL DMA-BUF rendering",
    )

proc initTarget(state: EglDmabuf, target: var GlDmabufTarget, width, height: int32) =
  target.color.initTarget(width, height)
  target.image = egl.eglCreateImage(
    display,
    state.context,
    EGL_GL_TEXTURE_2D,
    cast[pointer](target.color.texture.textureId.uint),
    nil,
  )
  if target.image == nil:
    raise newException(
      DmabufUnavailableError, "Could not create an EGLImage for OpenGL DMA-BUF export"
    )
  # The query writes a modifier for each plane. DMA-BUF images can have up to four.
  var fourcc, planes: cint
  var modifiers: array[4, uint64]
  if egl.eglExportDMABUFImageQueryMESA(
    display, target.image, fourcc.addr, planes.addr, modifiers[0].addr
  ) == 0 or planes != 1 or fourcc == 0:
    raise newException(
      DmabufUnavailableError,
      "OpenGL texture cannot be exported as a single DMA-BUF plane",
    )
  target.info = DmabufDescriptor(
    width: width.uint32,
    height: height.uint32,
    fourcc: cast[uint32](fourcc),
    modifier: modifiers[0],
  )

proc beginDmabufFrame*(
    state: EglDmabuf, width, height: float32
): tuple[framebuffer: GLuint, resized: bool] =
  state.activate()
  if not (
    width >= 1 and height >= 1 and width.float64 <= state.maxWidth.float64 and
    height.float64 <= state.maxHeight.float64
  ):
    raise newException(ValueError, "Frame size is outside OpenGL DMA-BUF image limits")
  let w = width.int32
  let h = height.int32
  result.resized =
    w != state.drawTarget.texture.width or h != state.drawTarget.texture.height
  if result.resized:
    var draw: GlColorTarget
    var targets: array[2, GlDmabufTarget]
    defer:
      for target in targets.mitems:
        target.destroy()
      draw.destroy()
      glBindFramebuffer(GL_FRAMEBUFFER, state.drawTarget.framebuffer)
    draw.initTarget(w, h)
    for target in targets.mitems:
      state.initTarget(target, w, h)
    swap(state.drawTarget, draw)
    swap(state.targets, targets)

  for i, target in state.targets.pairs:
    if not target.storage.held:
      state.targetIndex = i
      state.ready = false
      result.framebuffer = state.drawTarget.framebuffer
      return
  raise
    newException(DmabufBusyError, "Both OpenGL DMA-BUF frames are held by consumers")

proc endDmabufFrame*(state: EglDmabuf) =
  let width = state.drawTarget.texture.width
  let height = state.drawTarget.texture.height
  defer:
    glBindFramebuffer(GL_FRAMEBUFFER, state.drawTarget.framebuffer)
  glDisable(GL_SCISSOR_TEST)
  glBindFramebuffer(GL_READ_FRAMEBUFFER, state.drawTarget.framebuffer)
  glBindFramebuffer(
    GL_DRAW_FRAMEBUFFER, state.targets[state.targetIndex].color.framebuffer
  )
  # DMA-BUF consumers read row zero as the top of the frame.
  glBlitFramebuffer(
    0, 0, width, height, 0, height, width, 0, GL_COLOR_BUFFER_BIT, GL_NEAREST.GLenum
  )
  state.ready = true

proc takeDmabufFrame*(state: EglDmabuf): DmabufFrame =
  if not state.ready:
    raise newException(ValueError, "No submitted OpenGL DMA-BUF frame is available")
  state.activate()
  glFinish()
  let target = addr state.targets[state.targetIndex]
  var fd = -1.cint
  var stride, offset: cint
  if egl.eglExportDMABUFImageMESA(
    display, target.image, fd.addr, stride.addr, offset.addr
  ) == 0 or fd < 0 or stride <= 0 or offset < 0:
    if fd >= 0:
      discard posix.close(fd)
    raise
      newException(DmabufUnavailableError, "Could not export the OpenGL DMA-BUF plane")
  if fcntl(fd, F_SETFD, FD_CLOEXEC) < 0:
    discard posix.close(fd)
    raise newException(IOError, "Could not set close-on-exec on the OpenGL DMA-BUF FD")

  var info = target.info
  info.fd = fd
  info.stride = stride.uint32
  info.offset = offset.uint32
  result = target.storage.leaseFrame(info)
  state.ready = false
