import std/unittest

import figdraw/commons
import figdraw/fignodes

proc labelArrangement(): GlyphArrangement =
  let source = initArrangementRunes("abc")
  initGlyphArrangement(
    spans = @[0 .. 2],
    fonts = @[GlyphFont(lineHeight: 12)],
    textLayout = FigTextLayout(
      lines: @[0 .. 2],
      sourceRunes: source,
      runes: source,
      positions: @[vec2(0, 0), vec2(8, 0), vec2(16, 0)],
    ),
  )

suite "boxed Fig payloads":
  test "copying a text Fig shares glyph storage":
    let node = Fig(kind: nkText, textLayout: labelArrangement())
    let copied = node
    check copied.textLayout.sameGlyphStorage(node.textLayout)
    check copied.textLayout.sourceRunes.sameUtf8Runes(node.textLayout.sourceRunes)

  test "writing through a copy leaves the original unchanged":
    let node = Fig(kind: nkText, textLayout: labelArrangement())
    var edited = node
    edited.textLayout.edit().positions[1].x = 99
    edited.textLayout.edit().spans.add 3 .. 3
    check not edited.textLayout.sameGlyphStorage(node.textLayout)
    check node.textLayout.positions[1].x == 8
    check node.textLayout.spans == @[0 .. 2]
    check edited.textLayout.positions[1].x == 99
    check edited.textLayout.spans == @[0 .. 2, 3 .. 3]
    # The rune buffer is immutable, so it stays shared after the unshare.
    check edited.textLayout.runes.sameUtf8Runes(node.textLayout.runes)

  test "a sole owner is edited in place":
    var arrangement = labelArrangement()
    let before = unsafeAddr arrangement.glyphData()
    arrangement.lines = @[0 .. 1]
    check unsafeAddr(arrangement.glyphData()) == before

  test "default arrangements and runes read as empty":
    let empty = GlyphArrangement()
    check empty.lines.len == 0
    check empty.spans.len == 0
    check empty.runes.isNil
    check empty.runes.len == 0
    var filled = empty
    filled.edit().spans.add 0 .. 0
    check filled.spans.len == 1
    check empty.spans.len == 0

  test "drawable ops are shared and copy on write":
    let node = Fig(kind: nkDrawable, drawOps: @[drawableLine(vec2(0, 0), vec2(4, 0))])
    var edited = node
    check edited.drawOps.sameDrawOps(node.drawOps)
    edited.drawOps.add drawableLine(vec2(0, 0), vec2(0, 4))
    edited.drawOps.edit()[0].b = vec2(8, 0)
    check node.drawOps.len == 1
    check node.drawOps[0].b == vec2(4, 0)
    check edited.drawOps.len == 2
    check edited.drawOps[0].b == vec2(8, 0)
    check not edited.drawOps.sameDrawOps(node.drawOps)

  test "empty drawable ops":
    var ops: DrawOps
    check ops.len == 0
    for op in ops:
      check false
    ops.add drawableLine(vec2(0, 0), vec2(1, 1))
    check ops.len == 1

  test "reading through a var never unshares":
    let node = Fig(kind: nkText, textLayout: labelArrangement())
    var reader = node
    check reader.textLayout.positions[1].x == 8
    check reader.textLayout.spans.len == 1
    check reader.textLayout.lines == @[0 .. 2]
    check reader.textLayout.sameGlyphStorage(node.textLayout)

    let drawable =
      Fig(kind: nkDrawable, drawOps: @[drawableLine(vec2(0, 0), vec2(4, 0))])
    var opsReader = drawable
    check opsReader.drawOps[0].b == vec2(4, 0)
    check opsReader.drawOps[^1].b == vec2(4, 0)
    for i, op in opsReader.drawOps:
      check i == 0
    check opsReader.drawOps.sameDrawOps(drawable.drawOps)

  test "prepareDrawableStroke leaves ops without centered strokes shared":
    let drawable =
      Fig(kind: nkDrawable, drawOps: @[drawableLine(vec2(0, 0), vec2(4, 0))])
    var prepared = drawable
    prepared.prepareDrawableStroke()
    check prepared.drawOps.sameDrawOps(drawable.drawOps)

  test "drawable ops keep seq operations":
    var ops = toDrawOps(
      @[
        drawableLine(vec2(0, 0), vec2(1, 0)),
        drawableLine(vec2(0, 0), vec2(2, 0)),
        drawableLine(vec2(0, 0), vec2(3, 0)),
      ]
    )
    check ops.low == 0
    check ops.high == 2
    check ops[1 .. 2].len == 2
    check (@ops).len == 3
    ops.insert(drawableLine(vec2(0, 0), vec2(9, 0)), 1)
    check ops[1].b == vec2(9, 0)
    ops.delete(1)
    check ops[1].b == vec2(2, 0)
    ops.del(0)
    check ops.len == 2
    check ops[0].b == vec2(3, 0)
    ops.setLen(1)
    check ops.len == 1
    ops.setLen(0)
    check ops.len == 0

  test "nil still names empty runes":
    let missing: Utf8Runes = nil
    check missing.isNil
    check missing == nil
    var runes = initUtf8Runes("ab")
    check runes != nil
    runes = nil
    check runes.isNil
    check FigTextLayout(sourceRunes: nil).sourceRunes.isNil
