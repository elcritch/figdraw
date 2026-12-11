import std/[os, unittest]

import pkg/chroma
import pkg/pixie

import figdraw/commons
import figdraw/fignodes
import figdraw/figrender
import figdraw/common/fontutils
import figdraw/common/typefaces

import ./siwin_test_utils

const
  TextValue = "Hamburgefonstiv 0123"
  RegionX = 6
  RegionY = 14
  RegionW = 260
  RegionH = 32

proc textRenders(fg, bg: ColorRGBA): proc(w, h: float32): Renders {.closure.} =
  ## One line of `fg` text on a `bg` window.
  result = proc(w, h: float32): Renders =
    setFigDataDir(getCurrentDir() / "data")
    let
      typefaceId =
        loadTypeface("Ubuntu.ttf", readFile(figDataDir() / "Ubuntu.ttf"), TTF)
      font = FigFont(typefaceId: typefaceId, size: 15.0'f32)
      box = rect(10, 20, 260, 22)
      layout = typeset(
        rect(0, 0, box.w, box.h),
        [(fs(font, fill(fg)), TextValue)],
        hAlign = Left,
        vAlign = Top,
        minContent = false,
        wrap = false,
      )
    var list = RenderList()
    discard list.addRoot(
      Fig(kind: nkRectangle, zlevel: 0.ZLevel, screenBox: rect(0, 0, w, h), fill: bg)
    )
    discard list.addRoot(
      Fig(kind: nkText, zlevel: 0.ZLevel, screenBox: box, textLayout: layout)
    )
    result = Renders(layers: initOrderedTable[ZLevel, RenderList]())
    result.layers[0.ZLevel] = list

proc renderText(
    name: string, lcd: bool, fg, bg: ColorRGBA, transparent = false
): tuple[image: Image, lcdSupported: bool] =
  if lcd:
    putEnv("FIGDRAW_TEXT_LCD_FILTERING", "1")
  else:
    putEnv("FIGDRAW_TEXT_LCD_FILTERING", "0")
  defer:
    delEnv("FIGDRAW_TEXT_LCD_FILTERING")
  var lcdSupported = false
  let image = renderAndScreenshotOnce(
    makeRenders = textRenders(fg, bg),
    outputPath = ensureTestOutputDir() / name,
    windowW = 340,
    windowH = 112,
    title = "figdraw test: lcd text",
    clearColor = bg.color,
    transparent = transparent,
    onRendered = proc(ctx: BackendContext) =
      lcdSupported = ctx.supportsLcdText(),
  )
  (image, lcdSupported)

type RegionStats = object
  colorFringe: int ## Pixels whose red and blue differ by more than 48.
  maxChannelSpread: int
  ink: int ## Total distance from the background, in all channels.
  maxChannel: int
  solid: int ## Pixels within 24 of the text color in every channel.
  warmEntries, coolEntries: int
    ## Colored pixels just right of background, by which of red and blue
    ## is closer to the background: the leading edge of each stroke.

proc nearColor(px: ColorRGBX, c: ColorRGBA, tolerance: int): bool =
  abs(px.r.int - c.r.int) <= tolerance and abs(px.g.int - c.g.int) <= tolerance and
    abs(px.b.int - c.b.int) <= tolerance

proc stats(img: Image, fg, bg: ColorRGBA): RegionStats =
  for y in RegionY ..< RegionY + RegionH:
    for x in RegionX ..< RegionX + RegionW:
      let px = img[x, y]
      if px.nearColor(fg, 24):
        inc result.solid
      if img[x - 1, y].nearColor(bg, 8) and abs(px.r.int - px.b.int) > 48:
        # Red closer to the background than blue reads warm on a light
        # background, cool on a dark one; count by distance instead.
        if abs(px.r.int - bg.r.int) < abs(px.b.int - bg.b.int):
          inc result.warmEntries
        else:
          inc result.coolEntries
      let spread = abs(px.r.int - px.b.int)
      result.maxChannelSpread = max(result.maxChannelSpread, spread)
      if spread > 48:
        inc result.colorFringe
      result.ink +=
        abs(px.r.int - bg.r.int) + abs(px.g.int - bg.g.int) + abs(px.b.int - bg.b.int)
      result.maxChannel = max(result.maxChannel, max(px.r.int, max(px.g.int, px.b.int)))

suite "lcd subpixel text":
  setup:
    setFigUiScale(1.0'f32)

  for (label, fg, bg) in [
    ("dark on light", rgba(20, 20, 20, 255), rgba(255, 255, 255, 255)),
    ("light on dark", rgba(240, 240, 240, 255), rgba(16, 16, 16, 255)),
  ]:
    test "lcd text uses color fringes when supported: " & label:
      block render:
        let suffix = if fg.r < 128: "dark" else: "light"
        var gray, lcd: tuple[image: Image, lcdSupported: bool]
        try:
          gray = renderText("text_lcd_off_" & suffix & ".png", false, fg, bg)
          lcd = renderText("text_lcd_on_" & suffix & ".png", true, fg, bg)
        except ValueError:
          if getEnv("FIGDRAW_REQUIRE_GRAPHICS") == "1":
            raise
          skip()
          break render
        require gray.image.width >= RegionX + RegionW
        require gray.image.height >= RegionY + RegionH
        require lcd.image.width >= RegionX + RegionW
        require lcd.image.height >= RegionY + RegionH
        require gray.lcdSupported == lcd.lcdSupported
        let
          grayStats = gray.image.stats(fg, bg)
          lcdStats = lcd.image.stats(fg, bg)
        checkpoint "gray=" & $grayStats & " lcd=" & $lcdStats
        check grayStats.ink > 0
        check grayStats.maxChannelSpread <= 4
        if not lcd.lcdSupported:
          check lcdStats == grayStats
          break render
        check lcdStats.colorFringe > 40
        # Per-channel blending keeps about the same amount of ink.
        check lcdStats.ink.float > grayStats.ink.float * 0.75
        check lcdStats.ink.float < grayStats.ink.float * 1.5
        # Stems keep solid text color in every channel. The filter spreads
        # each edge across neighbouring subpixels, so fewer pixels are fully
        # covered than in grayscale.
        check lcdStats.solid.float > grayStats.solid.float * 0.2
        # On an RGB panel a stroke's left edge covers the pixel's right
        # (blue) subpixel first, so red stays nearer the background.
        check lcdStats.warmEntries > 3 * lcdStats.coolEntries
        if fg.r > 128:
          # Solid stems reach full brightness: coverage is not squared.
          check lcdStats.maxChannel >= 230

  test "lcd text on a transparent frame is grayscale and premultiplied":
    block render:
      var shot: Image
      try:
        shot = renderText(
          "text_lcd_transparent.png",
          true,
          rgba(255, 255, 255, 255),
          rgba(0, 0, 0, 0),
          transparent = true,
        ).image
      except ValueError:
        if getEnv("FIGDRAW_REQUIRE_GRAPHICS") == "1":
          raise
        skip()
        break render
      var
        hasInk = false
        hasTransparentBackground = false
        maxChannelSpread = 0
        maxAboveAlpha = 0
      for pixel in shot.data:
        let
          brightest = max(pixel.r, max(pixel.g, pixel.b)).int
          darkest = min(pixel.r, min(pixel.g, pixel.b)).int
        hasInk = hasInk or brightest > 0
        hasTransparentBackground = hasTransparentBackground or pixel.a == 0
        maxChannelSpread = max(maxChannelSpread, brightest - darkest)
        maxAboveAlpha = max(maxAboveAlpha, brightest - pixel.a.int)
      check hasInk
      check hasTransparentBackground
      check maxChannelSpread <= 1
      check maxAboveAlpha <= 1
