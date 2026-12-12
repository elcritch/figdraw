## Opt in with FIGDRAW_IOS_SIMULATOR=<device UDID> on an Xcode host.
import std/unittest

when defined(macosx) and not defined(ios):
  import std/[os, osproc, strutils, tempfiles]
  import pkg/pixie

  proc hasSun(image: Image): bool =
    let center = image[image.width div 2, image.height div 2]
    center.r > 230 and center.g in 120'u8 .. 220'u8 and center.b < 150

  proc hasSharpTitle(image: Image): bool =
    # The white title has vertical edges that cross from dark to light in
    # one pixel. Upscaling a 1x drawable to 2x or 3x spreads out that step.
    var edges = 0
    for y in image.height div 8 .. image.height div 5:
      for x in image.width div 4 .. 3 * image.width div 4:
        if abs(image[x, y].r.int - image[x - 1, y].r.int) > 150:
          inc edges
    edges > 20

  proc orbitsMoved(first, second: Image): bool =
    if first.width != second.width or first.height != second.height:
      return false
    # Compare only the central part of the app, excluding system UI and labels.
    var changes = 0
    for y in countup(first.height div 3, 2 * first.height div 3, 4):
      for x in countup(0, first.width - 1, 4):
        if abs(first[x, y].r.int - second[x, y].r.int) > 40:
          inc changes
    changes > 20

  proc verifyAnimation(device: string) =
    if getEnv("DEVELOPER_DIR").len == 0 and
        execProcess("xcode-select -p").strip == "/Library/Developer/CommandLineTools":
      putEnv("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
    let script = currentSourcePath().parentDir.parentDir / "tools/ios-simulator.sh"
    require execShellCmd(quoteShellCommand([script, device])) == 0
    let (file, path) = createTempFile("figdraw-orbits-", ".png")
    file.close()
    defer:
      removeFile(path)

    # Launch can return while UIKit is still showing the launch screen.
    var first: Image
    for attempt in 0 ..< 20:
      sleep(250)
      require execShellCmd(
        quoteShellCommand(["xcrun", "simctl", "io", device, "screenshot", path])
      ) == 0
      let frame = readImage(path)
      if frame.hasSun():
        if first.isNil:
          first = frame
        elif orbitsMoved(first, frame):
          check frame.hasSharpTitle()
          return
    if first.isNil:
      checkpoint "The app did not show the orange sun"
    else:
      checkpoint "No movement detected in the orbits"
    fail()

suite "iOS Simulator":
  test "UIKit presents successive FigDraw Metal frames":
    when defined(macosx) and not defined(ios):
      let device = getEnv("FIGDRAW_IOS_SIMULATOR")
      if device.len == 0:
        skip()
      else:
        verifyAnimation(device)
    else:
      skip()
