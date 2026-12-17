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
