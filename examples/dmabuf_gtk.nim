## Renders one frame in a separate process and displays it as a GTK4 texture.
## Requires GTK 4.14+ with DMA-BUF support and a Vulkan or EGL/OpenGL exporter.

import figdraw/commons

when HasDmabufApi and (UseVulkanBackend or UseOpenGlBackend):
  import std/[os, osproc, posix, strutils]
  import pkg/chroma
  import figdraw/[fignodes, figrender]
  when UseVulkanBackend:
    import figdraw/vulkan/vulkan_context
  else:
    import figdraw/opengl/glcontext

  {.passC: staticExec("pkg-config --cflags gtk4").strip().}
  {.passL: staticExec("pkg-config --libs gtk4").strip().}

  type
    GtkWidget {.importc, header: "<gtk/gtk.h>", incompleteStruct.} = object
    GdkDmabufTextureBuilder {.importc, header: "<gtk/gtk.h>", incompleteStruct.} = object
    GdkTexture {.importc, header: "<gtk/gtk.h>", incompleteStruct.} = object

    GError {.importc, header: "<gtk/gtk.h>", incompleteStruct.} = object
      message: cstring

  {.push importc, cdecl, header: "<gtk/gtk.h>".}
  proc gtk_init_check(): cint
  proc gtk_window_new(): ptr GtkWidget
  proc gtk_window_set_title(window: pointer, title: cstring)
  proc gtk_window_set_default_size(window: pointer, width, height: cint)
  proc gtk_window_set_child(window: pointer, child: ptr GtkWidget)
  proc gtk_window_present(window: pointer)
  proc gtk_window_destroy(window: pointer)
  proc gtk_widget_get_visible(widget: ptr GtkWidget): cint
  proc gtk_picture_new_for_paintable(paintable: pointer): ptr GtkWidget
  proc g_main_context_iteration(context: pointer, mayBlock: cint): cint
  proc g_object_ref(obj: pointer): pointer
  proc g_object_unref(obj: pointer)
  proc g_error_free(error: ptr GError)
  proc gdk_display_get_default(): pointer
  proc gdk_dmabuf_texture_builder_new(): ptr GdkDmabufTextureBuilder
  proc gdk_dmabuf_texture_builder_set_display(
    builder: ptr GdkDmabufTextureBuilder, display: pointer
  )

  proc gdk_dmabuf_texture_builder_set_width(
    builder: ptr GdkDmabufTextureBuilder, width: uint32
  )

  proc gdk_dmabuf_texture_builder_set_height(
    builder: ptr GdkDmabufTextureBuilder, height: uint32
  )

  proc gdk_dmabuf_texture_builder_set_fourcc(
    builder: ptr GdkDmabufTextureBuilder, fourcc: uint32
  )

  proc gdk_dmabuf_texture_builder_set_modifier(
    builder: ptr GdkDmabufTextureBuilder, modifier: uint64
  )

  proc gdk_dmabuf_texture_builder_set_n_planes(
    builder: ptr GdkDmabufTextureBuilder, count: cuint
  )

  proc gdk_dmabuf_texture_builder_set_fd(
    builder: ptr GdkDmabufTextureBuilder, plane: cuint, fd: cint
  )

  proc gdk_dmabuf_texture_builder_set_offset(
    builder: ptr GdkDmabufTextureBuilder, plane: cuint, offset: cuint
  )

  proc gdk_dmabuf_texture_builder_set_stride(
    builder: ptr GdkDmabufTextureBuilder, plane: cuint, stride: cuint
  )

  proc gdk_dmabuf_texture_builder_build(
    builder: ptr GdkDmabufTextureBuilder,
    destroy: proc(data: pointer) {.cdecl, raises: [].},
    data: pointer,
    error: pointer,
  ): ptr GdkTexture

  proc gdk_texture_download(texture: ptr GdkTexture, data: ptr uint8, stride: csize_t)
  {.pop.}

  var MsgCmsgCloexec {.importc: "MSG_CMSG_CLOEXEC", header: "<sys/socket.h>".}: cint
  const RunOnce {.booldefine: "figdraw.runOnce".} = false

  proc transferFrame(socket: SocketHandle, info: var DmabufDescriptor, sending: bool) =
    # Both processes run the same executable. The FD travels as ancillary
    # data and the packet carries the metadata for that particular image.
    var control: array[4, clong]
    let controlSize = CMSG_SPACE(csize_t(sizeof(cint)))
    doAssert controlSize <= csize_t(sizeof(control))
    var bytes = IOVec(iov_base: info.addr, iov_len: csize_t(sizeof(info)))
    var message = TMsgHdr(msg_iov: bytes.addr, msg_iovlen: 1, msg_control: control.addr)
    message.msg_controllen = typeof(message.msg_controllen)(controlSize)

    if sending:
      let header = CMSG_FIRSTHDR(message.addr)
      header.cmsg_level = SOL_SOCKET
      header.cmsg_type = SCM_RIGHTS
      header.cmsg_len = typeof(header.cmsg_len)(CMSG_LEN(csize_t(sizeof(cint))))
      copyMem(CMSG_DATA(header), info.fd.addr, sizeof(cint))
      if sendmsg(socket, message.addr, MSG_NOSIGNAL) != sizeof(info):
        raiseOSError(osLastError(), "Sending the DMA-BUF frame")
    else:
      let count = recvmsg(socket, message.addr, MsgCmsgCloexec)
      if count < 0:
        raiseOSError(osLastError(), "Receiving the DMA-BUF frame")
      let header = CMSG_FIRSTHDR(message.addr)
      if header == nil or header.cmsg_level != SOL_SOCKET or
          header.cmsg_type != SCM_RIGHTS or
          csize_t(header.cmsg_len) != CMSG_LEN(csize_t(sizeof(cint))):
        raise newException(IOError, "The renderer did not send a DMA-BUF descriptor")
      copyMem(info.fd.addr, CMSG_DATA(header), sizeof(cint))
      if count != sizeof(info) or (message.msg_flags and (MSG_CTRUNC or MSG_TRUNC)) != 0:
        discard posix.close(info.fd)
        raise newException(IOError, "Incomplete DMA-BUF frame")

  proc render(socket: cint) =
    defer:
      discard posix.close(socket)
    let ctx =
      when UseVulkanBackend:
        newDmabufContext(atlasSize = 64)
      else:
        newOpenGlDmabufContext(atlasSize = 64)
    defer:
      ctx.releaseBackendResources()

    let renderer = newFigRenderer(ctx)
    var nodes = newRenders()
    discard nodes.addRoot(
      0.ZLevel,
      Fig(
        kind: nkRectangle,
        screenBox: rect(72, 40, 336, 100),
        fill: rgba(235, 65, 21, 255),
      ),
    )
    renderer.renderFrame(nodes, vec2(480, 320), clearColor = color(0, 0, 0, 1))
    let frame = ctx.takeDmabufFrame()
    defer:
      frame.close()
    var info = frame.descriptor
    transferFrame(SocketHandle(socket), info, sending = true)

    # The viewer closes the connection after finishing with the texture.
    var unused: char
    while posix.read(socket, unused.addr, 1) < 0 and errno == EINTR:
      discard

  proc closeTextureFd(data: pointer) {.cdecl, raises: [].} =
    discard posix.close(cast[int](data).cint)

  proc importTexture(info: DmabufDescriptor): ptr GdkTexture =
    let builder = gdk_dmabuf_texture_builder_new()
    defer:
      g_object_unref(builder)
    gdk_dmabuf_texture_builder_set_display(builder, gdk_display_get_default())
    gdk_dmabuf_texture_builder_set_width(builder, info.width)
    gdk_dmabuf_texture_builder_set_height(builder, info.height)
    gdk_dmabuf_texture_builder_set_fourcc(builder, info.fourcc)
    gdk_dmabuf_texture_builder_set_modifier(builder, info.modifier)
    gdk_dmabuf_texture_builder_set_n_planes(builder, 1)
    gdk_dmabuf_texture_builder_set_fd(builder, 0, info.fd)
    gdk_dmabuf_texture_builder_set_stride(builder, 0, info.stride)
    gdk_dmabuf_texture_builder_set_offset(builder, 0, info.offset)
    var error: ptr GError
    result = gdk_dmabuf_texture_builder_build(
      builder, closeTextureFd, cast[pointer](info.fd.int), error.addr
    )
    if result == nil:
      discard posix.close(info.fd)
      let reason =
        if error == nil:
          "unknown error"
        else:
          $error.message
      if error != nil:
        g_error_free(error)
      raise newException(ValueError, "GTK could not import the DMA-BUF: " & reason)

  proc showFrame(socket: SocketHandle) =
    if gtk_init_check() == 0:
      raise newException(ValueError, "GTK could not open a display")
    var info: DmabufDescriptor
    transferFrame(socket, info, sending = false)
    let texture = importTexture(info)
    when RunOnce:
      defer:
        g_object_unref(texture)
      let stride = info.width.int * 4
      var pixels = newSeq[uint8](stride * info.height.int)
      gdk_texture_download(texture, pixels[0].addr, stride.csize_t)
      let top = 80 * stride + info.width.int div 2 * 4
      let bottom = 240 * stride + info.width.int div 2 * 4
      when cpuEndian == littleEndian:
        doAssert pixels[top ..< top + 4] == @[21'u8, 65, 235, 255]
        doAssert pixels[bottom ..< bottom + 4] == @[0'u8, 0, 0, 255]
      else:
        doAssert pixels[top ..< top + 4] == @[255'u8, 235, 65, 21]
        doAssert pixels[bottom ..< bottom + 4] == @[255'u8, 0, 0, 0]
      echo "GTK imported the DMA-BUF and verified its pixels"
    else:
      let window = gtk_window_new()
      discard g_object_ref(window)
      defer:
        g_object_unref(window)
      gtk_window_set_title(window, "FigDraw DMA-BUF")
      gtk_window_set_default_size(window, info.width.cint, info.height.cint)
      gtk_window_set_child(window, gtk_picture_new_for_paintable(texture))
      g_object_unref(texture)
      gtk_window_present(window)
      while gtk_widget_get_visible(window) != 0:
        discard g_main_context_iteration(nil, 1)
      gtk_window_destroy(window)

  proc run() =
    var sockets: array[2, cint]
    if socketpair(AF_UNIX, SOCK_SEQPACKET or SOCK_CLOEXEC, 0, sockets) != 0:
      raiseOSError(osLastError(), "Creating the renderer socket pair")
    var child: Process
    try:
      if fcntl(sockets[1], F_SETFD, 0) < 0:
        raiseOSError(osLastError(), "Preparing the renderer socket")
      child = startProcess(
        getAppFilename(), args = @["--render", $sockets[1]], options = {poParentStreams}
      )
      discard posix.close(sockets[1])
      sockets[1] = -1
      showFrame(SocketHandle(sockets[0]))
    finally:
      discard posix.close(sockets[0])
      if sockets[1] >= 0:
        discard posix.close(sockets[1])
      if child != nil:
        let status = child.waitForExit()
        child.close()
        if status != 0:
          raise newException(IOError, "Renderer exited with status " & $status)

  when isMainModule:
    if paramCount() == 2 and paramStr(1) == "--render":
      render(parseInt(paramStr(2)).cint)
    else:
      run()
else:
  {.error: "Build this example with OpenGL or Vulkan on Linux or FreeBSD".}
