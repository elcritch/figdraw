import std/[monotimes, times, unittest]

import figdraw
import figdraw/windowing

when UseMetalBackend and defined(macosx) and not defined(ios):
  import darwin/objc/runtime
  import darwin/core_foundation/cfrunloop
  import metalx/[cametal, objc_owned]

  proc drawableLayer(drawable: CAMetalDrawable): CAMetalLayer {.objc: "layer".}

  proc renderTree(size: Vec2): Renders =
    result = newRenders()
    discard result.addRoot(
      0.ZLevel,
      Fig(
        kind: nkRectangle,
        screenBox: rect(0, 0, size.x, size.y),
        fill: rgba(40, 90, 180, 255),
      ),
    )

  proc ignoreUpdate(update: MetalDisplayLinkUpdate) =
    discard update

  type ClaimsMetalContext = ref object of BackendContext

  method kind(ctx: ClaimsMetalContext): RendererBackendKind =
    rbMetal

  suite "Metal display link":
    test "a link pauses, sets its latency and closes without a window":
      if not metalDisplayLinkSupported():
        skip()
      else:
        withAutoreleasePool:
          let layer = fromRetained(CAMetalLayer.alloc().init())
          expect ValueError:
            discard newMetalDisplayLink(CAMetalLayer(nil), ignoreUpdate)
          expect ValueError:
            discard newMetalDisplayLink(layer.borrow, nil)
          var link = newMetalDisplayLink(layer.borrow, ignoreUpdate, paused = true)
          require not link.isNil
          check link.paused
          link.paused = false
          check not link.paused
          link.preferredFrameLatency = 1
          check link.preferredFrameLatency == 1
          link.close()
          link.close()
          check link.paused
          # Releasing a scheduled link without closing it invalidates it.
          link = newMetalDisplayLink(layer.borrow, ignoreUpdate)
          require not link.isNil
          link = nil

    test "a renderer takes a link only when its context renders supplied drawables":
      if not metalDisplayLinkSupported():
        skip()
      else:
        withAutoreleasePool:
          let layer = fromRetained(CAMetalLayer.alloc().init())
          let renderer = newFigRenderer(
            ClaimsMetalContext(),
            SiwinRenderBackend(metalLayer: MetalLayerHandle(layer: layer.borrow)),
          )
          check renderer.newMetalDisplayLink(ignoreUpdate).isNil

    test "a visible window's link offers its layer's drawables for rendering":
      let
        renderer = newFigRenderer(atlasSize = 192, backendState = SiwinRenderBackend())
        window = newSiwinWindow(size = ivec2(160, 120), title = "figdraw display link")
      try:
        renderer.setupBackend(window)
        if renderer.backendKind() != rbMetal or not metalDisplayLinkSupported():
          skip()
        else:
          window.firstStep(true)
          let layer = renderer.backendState.metalLayer.layer
          var
            updates = 0
            rendered = 0
            foreignDrawables = 0
          let link = renderer.newMetalDisplayLink(
            proc(update: MetalDisplayLinkUpdate) =
              inc updates
              if update.drawable.drawableLayer() != layer:
                inc foreignDrawables
              if rendered == 0:
                let size = window.logicalSize()
                var renders = renderTree(size)
                renderer.ctx.withMetalDrawable(update.drawable):
                  renderer.beginFrame()
                  renderer.renderFrame(renders, size)
                  renderer.endFrame()
                inc rendered
          )
          require not link.isNil
          # A linked layer must not acquire its own drawable.
          expect UnpacedFrameError:
            var renders = renderTree(window.logicalSize())
            renderer.renderFrame(renders, window.logicalSize())
          let deadline = getMonoTime() + initDuration(seconds = 30)
          while updates < 3 and getMonoTime() < deadline:
            discard kCFRunLoopDefaultMode.runInMode(0.02, false)
          link.close()
          check updates >= 3
          check rendered == 1
          check foreignDrawables == 0
      finally:
        if window.opened:
          window.close()
