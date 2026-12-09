import figdraw/commons

when HasDmabufApi and UseOpenGlBackend:
  import std/[os, posix, unittest]
  import pkg/[chroma, pixie]
  import figdraw/[fignodes, figrender]
  import figdraw/opengl/glcontext

  suite "OpenGL DMA-BUF export":
    test "exports frames and keeps held buffers across backpressure and resize":
      var ctx: OpenGlContext
      try:
        ctx = newOpenGlDmabufContext(atlasSize = 64)
      except DmabufUnavailableError:
        if getEnv("FIGDRAW_REQUIRE_DMABUF") == "1":
          raise
        skip()

      if ctx != nil:
        defer:
          ctx.releaseBackendResources()

        let renderer = newFigRenderer(ctx)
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
          discard ctx.takeDmabufFrame()

        renderer.renderFrame(nodes, size, clearColor = color(0.5, 0.25, 0.0, 0.5))
        let first = ctx.takeDmabufFrame()
        let info = first.descriptor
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
          discard ctx.takeDmabufFrame()

        renderer.renderFrame(nodes, size)
        let second = ctx.takeDmabufFrame()
        expect DmabufBusyError:
          renderer.renderFrame(nodes, size)
        let secondFd = second.descriptor.fd
        second.close()
        check fcntl(secondFd, F_GETFD) == -1

        renderer.renderFrame(nodes, size)
        let reused = ctx.takeDmabufFrame()
        renderer.renderFrame(nodes, vec2(51, 29))
        let resized = ctx.takeDmabufFrame()
        check resized.descriptor.width == 51
        check resized.descriptor.height == 29
        check first.descriptor.width == 37
        check fcntl(info.fd, F_GETFD) != -1

        # Closing the inactive EGL context must leave the other renderer current.
        other.renderFrame(nodes, size)
        ctx.releaseBackendResources()
        let otherFrame = otherCtx.takeDmabufFrame()
        check otherFrame.descriptor.width == 37
        otherFrame.close()
        check fcntl(info.fd, F_GETFD) != -1
        first.close()
        reused.close()
        resized.close()
        expect ValueError:
          renderer.renderFrame(nodes, size)
