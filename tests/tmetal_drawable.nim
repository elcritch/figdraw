import std/unittest
import figdraw

when UseMetalBackend:
  import darwin/objc/runtime
  import darwin/core_graphics/cggeometry
  import metalx/[cametal, metal, objc_owned]
  from figdraw/metal/metal_context import newContext

  proc renderDeferred(ctx: BackendContext): ObjcOwned[MTLDrawable] =
    ctx.deferNextPresent()
    ctx.beginFrame(vec2(32, 32), clearMain = true, clearMainColor = color(0, 0, 0, 1))
    ctx.endFrame()
    ctx.takeDeferredDrawable()

  suite "Metal drawable handoff":
    test "only the requested frame uses the caller's drawable":
      let device = fromRetained(MTLCreateSystemDefaultDevice())
      if device.isNil:
        skip()
      else:
        withAutoreleasePool:
          let ctx: BackendContext = newContext(atlasSize = 32, maxQuads = 8)
          let layer = fromRetained(CAMetalLayer.alloc().init())
          layer.borrow.setDevice(ctx.metalDevice())
          layer.borrow.setDrawableSize(CGSize(width: 32, height: 32))
          let drawable = layer.borrow.nextDrawable()
          require not drawable.isNil
          let other = fromRetained(CAMetalLayer.alloc().init())
          ctx.setPresentLayer(other.borrow)
          expect ValueError:
            ctx.withMetalDrawable(drawable):
              discard
          ctx.setPresentLayer(layer.borrow)
          expect ValueError:
            ctx.withMetalDrawable(nil):
              discard
          expect IOError:
            ctx.withMetalDrawable(drawable):
              raise newException(IOError, "cancel before rendering")
          ctx.withMetalDrawable(drawable):
            expect ValueError:
              ctx.withMetalDrawable(drawable):
                discard
            expect ValueError:
              ctx.setPresentLayer(other.borrow)
            let first = ctx.renderDeferred()
            check first.borrow == cast[MTLDrawable](drawable)
            let second = ctx.renderDeferred()
            check not second.isNil
            check second.borrow != first.borrow

  when defined(macosx) and not defined(ios):
    import std/[monotimes, times]
    import darwin/app_kit
    import darwin/foundation/[nsdate, nsgeometry, nsrunloop]
    import figdraw/windowing/siwinmetal

    type CATransaction = ptr object of NSObject
    proc flush(t: typedesc[CATransaction]) {.objc: "flush".}

    proc objc_initWeak(location: ptr pointer, value: pointer): pointer {.importc, cdecl.}
    proc objc_storeWeak(location: ptr pointer, value: pointer): pointer {.importc, cdecl.}
    proc objc_loadWeak(location: ptr pointer): pointer {.importc, cdecl.}
    proc objc_destroyWeak(location: ptr pointer) {.importc, cdecl.}

    suite "Metal window ownership":
      test "closing the Cocoa window releases its Metal view and layer":
        let device = fromRetained(MTLCreateSystemDefaultDevice())
        if device.isNil:
          skip()
        else:
          var view, layer: pointer
          discard objc_initWeak(addr view, nil)
          discard objc_initWeak(addr layer, nil)
          defer:
            objc_destroyWeak(addr layer)
            objc_destroyWeak(addr view)
          withAutoreleasePool:
            discard NSApplication.sharedApplication()
            let window = fromRetained(
              NSWindow.alloc().initWithContentRect(
                NSMakeRect(0, 0, 32, 32), NSWindowStyleMaskBorderless,
                NsBackingStoreBuffered, false,
              )
            )
            require not window.isNil
            window.borrow.setReleasedWhenClosed(false)
            let handle = attachMetalLayerToWindowPtr(
              cast[pointer](window.borrow), 32, 32, device.borrow
            )
            require not handle.hostView.isNil
            require not handle.layer.isNil
            discard objc_storeWeak(addr view, cast[pointer](handle.hostView))
            discard objc_storeWeak(addr layer, cast[pointer](handle.layer))
            window.borrow.close()
          # Core Animation can keep the layer until it commits the view removal.
          let deadline = getMonoTime() + initDuration(seconds = 5)
          while getMonoTime() < deadline:
            withAutoreleasePool:
              CATransaction.flush()
              if objc_loadWeak(addr view).isNil and objc_loadWeak(addr layer).isNil:
                break
              NSRunLoop.current().runUntilDate(NSDate.withTimeIntervalSinceNow(0.01))
          withAutoreleasePool:
            check objc_loadWeak(addr view).isNil
            check objc_loadWeak(addr layer).isNil
