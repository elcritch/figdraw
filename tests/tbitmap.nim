import figdraw/bitmap

when defined(nimony):
  import std/[assertions, syncio]

  template suite(name: string, body: untyped) =
    body

  template test(name: string, body: untyped) =
    block:
      try:
        body
        echo "[OK] ", name
      except ErrorCode as error:
        echo "[FAIL] ", name, " (", error, ")"
        quit 1

  template check(cond: bool) =
    assert cond

else:
  import std/unittest
  from pixie/common import nil

suite "FigDraw bitmap":
  test "straight and premultiplied pixels share a four-byte format":
    check sizeof(ColorRGBX) == 4 and sizeof(ColorRGBA) == 4
    let image = newImage(3, 2)
    image[2, 1] = rgba(255, 0, 128, 128)
    check image[2, 1] == rgbx(128, 0, 64, 128)
    check image[2, 1].rgba == rgba(255, 0, 127, 128)
    check image.data[5] == image[2, 1]
    check blendNormal(rgbx(0, 0, 255, 255), image[2, 1]) == rgbx(128, 0, 191, 255)

  test "bounds, clipping, and copy preserve image ownership":
    let image = newImage(4, 3)
    check image.opaqueBounds() == rect(0, 0, 0, 0)
    image[-1, 0] = rgba(255, 0, 0, 255)
    image[4, 0] = rgbx(30, 30, 30, 30)
    check image[-1, 0] == rgbx(0, 0, 0, 0)
    check image.opaqueBounds() == rect(0, 0, 0, 0)
    image[1, 1] = rgba(255, 0, 0, 1)
    image[3, 1] = rgbx(30, 30, 30, 30)
    check image.opaqueBounds() == rect(1, 1, 3, 1)
    let duplicate = image.copy()
    duplicate.fill(rgba(0, 255, 0, 128))
    check image[1, 1].a == 1
    check duplicate[0, 0] == rgbx(0, 128, 0, 128)
    let sameSize = image.resize(4, 3)
    sameSize.fill(rgbx(0, 0, 0, 0))
    check image[3, 1].a == 30

  test "mip reduction averages premultiplied channels":
    let image = newImage(2, 2)
    image[0, 0] = rgba(255, 0, 0, 252)
    image[1, 0] = rgba(0, 255, 0, 128)
    image[0, 1] = rgba(0, 0, 255, 252)
    image[1, 1] = rgba(255, 255, 255, 0)
    check image.resize(1, 1)[0, 0] == rgbx(63, 32, 63, 158)

    when defined(nimony):
      # Pixie's scalar kernel rounds fractional averages to the nearest byte.
      image[0, 0] = rgba(255, 0, 0, 255)
      image[0, 1] = rgba(0, 0, 255, 255)
      check image.resize(1, 1)[0, 0] == rgbx(64, 32, 64, 160)

  test "odd edges, mixed scale factors, and one-pixel mip levels match Pixie":
    let image = newImage(5, 3)
    for y in 0 ..< image.height:
      for x in 0 ..< image.width:
        let alpha = uint8(17 * (x + y * image.width))
        image[x, y] = rgba(255, uint8(12 * x), uint8(75 * y), alpha)

    # Reference alpha values from Pixie 6.1.0.
    template checkSize(w, h: int, expected: untyped) =
      block:
        let resized = image.resize(w, h)
        check resized.width == w and resized.height == h
        var alphas: seq[uint8] = @[]
        for i in 0 ..< resized.data.len:
          alphas.add resized.data[i].a
        check alphas == expected

    checkSize(2, 1, @[64'u8, 78])
    checkSize(
      3, 5, @[5'u8, 27, 50, 40, 68, 96, 91, 119, 147, 142, 170, 198, 141, 163, 186]
    )
    checkSize(1, 7, @[42'u8, 50, 58, 66, 75, 69, 61])
    let doubled = image.resize(10, 6)
    for y in 0 ..< doubled.height:
      for x in 0 ..< doubled.width:
        check doubled[x, y] == image[x div 2, y div 2]

  test "resize rejects invalid dimensions":
    let image = newImage(2, 2)
    when defined(nimony):
      var rejected = false
      try:
        discard image.resize(0, 1)
      except ErrorCode as e:
        rejected = e == BitmapError
      check rejected
    else:
      expect BitmapError:
        discard image.resize(0, 1)
      # A caller holding an upstream Pixie image can use the same entry point.
      let pixieImage: common.Image = image
      check pixieImage.resize(1, 1).width == 1
