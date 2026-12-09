import figdraw/commons

when HasDmabufApi and UseOpenGlBackend:
  import std/[dynlib, os, posix, strutils, unittest]
  import pkg/opengl
  import figdraw
  import figdraw/opengl/glcontext

  proc readImportedFrame(info: DmabufDescriptor): Image =
    # Import the descriptor in the current consumer context with its own textures.
    let egl = loadLib("libEGL.so.1")
    doAssert egl != nil
    defer:
      unloadLib(egl)
    let
      getDisplay = cast[proc(): pointer {.cdecl.}](egl.symAddr("eglGetCurrentDisplay"))
      query = cast[proc(display: pointer, name: cint): cstring {.cdecl.}](egl.symAddr(
        "eglQueryString"
      ))
      createImage = cast[proc(
        display, context: pointer, target: cuint, buffer: pointer, attrs: ptr int
      ): pointer {.cdecl.}](egl.symAddr("eglCreateImage"))
      destroyImage = cast[proc(display, image: pointer): cuint {.cdecl.}](egl.symAddr(
        "eglDestroyImage"
      ))
      getProc =
        cast[proc(name: cstring): pointer {.cdecl.}](egl.symAddr("eglGetProcAddress"))
      bindImage = cast[proc(target: GLenum, image: pointer) {.cdecl.}](getProc(
        "glEGLImageTargetTexture2DOES"
      ))
    const
      EGL_EXTENSIONS = 0x3055.cint
      EGL_LINUX_DMA_BUF_EXT = 0x3270.cuint
      EGL_NONE = 0x3038
      DrmModifierInvalid = (1'u64 shl 56) - 1
    let display = getDisplay()
    doAssert display != nil, "The consumer EGL context must be current"
    let extensions = ($query(display, EGL_EXTENSIONS)).splitWhitespace()
    if bindImage == nil or "EGL_EXT_image_dma_buf_import" notin extensions:
      return nil
    var attrs = @[
      0x3057,
      info.width.int,
      0x3056,
      info.height.int, # EGL_WIDTH, EGL_HEIGHT
      0x3271,
      cast[int32](info.fourcc).int, # EGL_LINUX_DRM_FOURCC_EXT
      0x3272,
      info.fd.int,
      0x3273,
      info.offset.int,
      0x3274,
      info.stride.int, # Plane 0
    ]
    if info.modifier != DrmModifierInvalid:
      if "EGL_EXT_image_dma_buf_import_modifiers" notin extensions:
        return nil
      attrs.add(
        [
          0x3443,
          cast[int32](info.modifier and 0xffffffff'u64).int,
          0x3444,
          cast[int32](info.modifier shr 32).int,
        ]
      )
    attrs.add(EGL_NONE)
    let image = createImage(display, nil, EGL_LINUX_DMA_BUF_EXT, nil, attrs[0].addr)
    doAssert image != nil, "Could not import the exported DMA-BUF into EGL"
    defer:
      discard destroyImage(display, image)

    var texture, framebuffer: GLuint
    glGenTextures(1, texture.addr)
    glGenFramebuffers(1, framebuffer.addr)
    defer:
      glDeleteFramebuffers(1, framebuffer.addr)
      glDeleteTextures(1, texture.addr)
    glBindTexture(GL_TEXTURE_2D, texture)
    bindImage(GL_TEXTURE_2D, image)
    glBindFramebuffer(GL_FRAMEBUFFER, framebuffer)
    glFramebufferTexture2D(
      GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, texture, 0
    )
    doAssert glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE
    result = newImage(info.width.int, info.height.int)
    glReadPixels(
      0,
      0,
      info.width.GLsizei,
      info.height.GLsizei,
      GL_RGBA,
      GL_UNSIGNED_BYTE,
      result.data[0].addr,
    )

  suite "OpenGL DMA-BUF export":
    test "exports frames and keeps held buffers across backpressure and resize":
      var renderer: FigRenderer[NoRendererBackendState]
      try:
        renderer = newSharedFrameRenderer(atlasSize = 64)
      except SharedFrameUnavailableError:
        if getEnv("FIGDRAW_REQUIRE_DMABUF") == "1":
          raise
        skip()

      if renderer != nil:
        defer:
          renderer.closeSharedFrameRenderer()

        let otherCtx = newOpenGlDmabufContext(atlasSize = 64)
        defer:
          otherCtx.releaseBackendResources()
        let other = newFigRenderer(otherCtx)

        var nodes = newRenders()
        discard nodes.addRoot(
          0.ZLevel,
          Fig(
            kind: nkRectangle,
            screenBox: rect(4, 4, 16, 8),
            fill: rgba(235, 65, 21, 255),
          ),
        )
        let size = vec2(37, 24)
        expect ValueError:
          discard renderer.takeSharedFrame()

        renderer.renderFrame(nodes, size, clearColor = color(0.5, 0.25, 0.0, 0.5))
        let first = renderer.takeSharedFrame()
        let descriptor = first.sharedDescriptor()
        require descriptor.kind == sfDmabuf
        let info = descriptor.dmabuf
        check info.fd >= 0
        check (fcntl(info.fd, F_GETFD) and FD_CLOEXEC) != 0
        check info.width == 37
        check info.height == 24
        check info.stride >= 148'u32
        check info.fourcc != 0
        check renderer.takeScreenshot()[8, 8] == rgbx(235, 65, 21, 255)
        let pixel = renderer.takeScreenshot()[0, 0]
        check abs(pixel.r.int - 64) <= 1
        check abs(pixel.g.int - 32) <= 1
        check abs(pixel.a.int - 128) <= 1

        expect ValueError:
          discard renderer.takeSharedFrame()

        renderer.renderFrame(nodes, size)
        let second = renderer.takeSharedFrame()
        expect SharedFrameBusyError:
          renderer.renderFrame(nodes, size)
        let secondFd = second.sharedDescriptor().dmabuf.fd
        second.close()
        check fcntl(secondFd, F_GETFD) == -1

        renderer.renderFrame(nodes, size)
        let reused = renderer.takeSharedFrame()
        renderer.renderFrame(nodes, vec2(51, 29))
        let resized = renderer.takeSharedFrame()
        check resized.descriptor.width == 51
        check resized.descriptor.height == 29
        check first.descriptor.width == 37
        check fcntl(info.fd, F_GETFD) != -1

        # Closing the inactive EGL context must leave the other renderer current.
        other.renderFrame(nodes, size)
        renderer.closeSharedFrameRenderer()
        check fcntl(info.fd, F_GETFD) != -1
        let imported = readImportedFrame(info)
        if getEnv("FIGDRAW_REQUIRE_DMABUF") == "1":
          require imported != nil
        if imported != nil:
          check imported[8, 8] == rgbx(235, 65, 21, 255)
          check imported[8, 17] == pixel
        let otherFrame = otherCtx.takeDmabufFrame()
        check otherFrame.descriptor.width == 37
        otherFrame.close()
        first.close()
        reused.close()
        resized.close()
        expect ValueError:
          renderer.renderFrame(nodes, size)
