import figdraw/commons

when UseVulkanBackend and (defined(linux) or defined(freebsd)) and
    not defined(emscripten):
  import std/[os, posix, unittest]
  import pkg/[chroma, pixie]
  import figdraw/[fignodes, figrender]
  import figdraw/vulkan/vulkan_context

  suite "Vulkan DMA-BUF export":
    test "exports RGBA frames and waits for their consumers before reusing a buffer":
      var renderer: FigRenderer[NoRendererBackendState]
      try:
        renderer = newSharedFrameRenderer(atlasSize = 64)
      except SharedFrameUnavailableError:
        if getEnv("FIGDRAW_REQUIRE_DMABUF") == "1":
          raise
        skip()
      if renderer != nil:
        let ctx = VulkanContext(renderer.ctx)
        defer:
          renderer.closeSharedFrameRenderer()
          check ctx.validationErrorCount() == 0

        var nodes = newRenders()
        discard nodes.addRoot(
          0.ZLevel,
          Fig(
            kind: nkRectangle,
            screenBox: rect(4, 4, 16, 16),
            fill: rgba(233, 52, 19, 255),
          ),
        )
        let size = vec2(37, 24)
        template drawFrame(size: Vec2) =
          renderer.renderFrame(nodes, size, clearColor = color(0.5, 0.25, 0.0, 0.5))

        expect ValueError:
          discard ctx.takeDmabufFrame()
        drawFrame(size)
        let first = renderer.takeSharedFrame()
        let descriptor = first.sharedDescriptor()
        require descriptor.kind == sfDmabuf
        let info = descriptor.dmabuf
        check info.fd >= 0
        check (fcntl(info.fd, F_GETFD) and FD_CLOEXEC) != 0
        check info.width == 37
        check info.height == 24
        check info.stride >= 148'u32
        check info.fourcc == 0x34324241'u32
        check info.modifier == 0
        check ctx.readPixels()[8, 8] == rgbx(233, 52, 19, 255)
        let pixel = ctx.readPixels()[0, 0]
        check abs(pixel.r.int - 64) <= 1
        check abs(pixel.g.int - 32) <= 1
        check pixel.b == 0
        check abs(pixel.a.int - 128) <= 1
        expect ValueError:
          discard ctx.takeDmabufFrame()

        drawFrame(size)
        var second = ctx.takeDmabufFrame()
        let secondFd = second.descriptor.fd
        check secondFd != info.fd
        when defined(linux):
          # Each export gets a new FD. The inode identifies the DMA-BUF itself.
          var firstStat, secondStat: Stat
          check fstat(info.fd, firstStat) == 0
          check fstat(secondFd, secondStat) == 0
          check (firstStat.st_dev, firstStat.st_ino) !=
            (secondStat.st_dev, secondStat.st_ino)
        expect DmabufBusyError:
          drawFrame(size)

        second = nil
        check fcntl(secondFd, F_GETFD) == -1
        drawFrame(size)
        let reused = ctx.takeDmabufFrame()
        check reused.descriptor.width == info.width

        drawFrame(vec2(51, 29))
        let resized = ctx.takeDmabufFrame()
        check resized.descriptor.width == 51
        check resized.descriptor.height == 29
        renderer.closeSharedFrameRenderer()
        expect ValueError:
          drawFrame(size)
        check first.descriptor.width == 37
        check fcntl(info.fd, F_GETFD) != -1

        first.close()
        first.close()
        check fcntl(info.fd, F_GETFD) == -1
        expect ValueError:
          discard first.descriptor
        reused.close()
        resized.close()
