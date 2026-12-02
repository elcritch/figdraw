import std/unittest

when defined(features.figdraw.pdf):
  import std/[base64, os, sequtils, strutils, tempfiles]
  import pkg/pixie
  from pkg/zippy import compress, dfZlib
  import figdraw/common/[fonttypes, typefaces]
  import figdraw/figrender
  import figdraw/pdfs/pdf
  import figdraw/software/context

  proc stream(data: string, attributes = ""): string =
    "<< /Length " & $data.len & " " & attributes & " >>\nstream\n" & data & "\nendstream"

  const
    DefaultFont = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
    DefaultContents = """
      0 0 1 rg 0 30 100 30 re f
      q 20 25 36 25 re W n
      1 0 0 rg BT /F1 14 Tf 1 0 0 1 13 32 Tm (ABCABC) Tj ET Q
      0 1 0 rg 24 33 4 25 re f
      q 20 0 0 20 70 0 cm /Im Do Q
    """
    DefaultImage = stream(
      "\xFF\x00\x00\xFF\x00\x00\x00\x00\xFF\x00\x00\xFF",
      "/Type /XObject /Subtype /Image /Width 2 /Height 2" &
        " /ColorSpace /DeviceRGB /BitsPerComponent 8",
    )
    BlackGrayJpeg = """
/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHB
wgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/wAALCAACAAIBAREA/8QAFAABAAAAAAAAAAAA
AAAAAAAACP/EABQQAQAAAAAAAAAAAAAAAAAAAAD/2gAIAQEAAD8AP7//2Q==
"""
    BlackRgbJpeg = """
/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHB
wgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIyMjIy
MjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAACAAIDASIAAhEBAx
EB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAj/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFAEBAAAAAAAA
AAAAAAAAAAAAAP/EABQRAQAAAAAAAAAAAAAAAAAAAAD/2gAMAwEAAhEDEQA/AJ/AB//Z
"""

  proc fixture(
      contents = DefaultContents,
      image = DefaultImage,
      font = DefaultFont,
      extraObjects: seq[string] = @[],
  ): string =
    var objects = @[
      "<< /Type /Catalog /Pages 2 0 R >>",
      "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] /MediaBox [0 0 100 60]" &
        " /Resources << /Font << /F1 6 0 R >> /XObject << /Im 7 0 R >>" &
        " /ExtGState << /Half << /ca 0.5 >> >> >> >>",
      "<< /Type /Page /Parent 2 0 R /Contents 5 0 R >>",
      "<< /Type /Page /Parent 2 0 R /CropBox [10 10 70 50] /Rotate 90" &
        " /Contents 8 0 R /Resources << /XObject << /Fo 9 0 R >> >> >>",
      stream(contents),
      font,
      image,
      stream("/Fo Do"),
      stream(
        "1 0.5 0 rg 0 0 30 30 re f",
        "/Type /XObject /Subtype /Form /BBox [0 0 20 20] /Matrix [1 0 0 1 10 10]",
      ),
    ]
    objects.add extraObjects
    result = "%PDF-1.4\n"
    var offsets: seq[int]
    for index, obj in objects:
      offsets.add result.len
      result.add $(index + 1) & " 0 obj\n" & obj & "\nendobj\n"
    let start = result.len
    result.add "xref\n0 " & $(objects.len + 1) & "\n0000000000 65535 f \n"
    for offset in offsets:
      result.add align($offset, 10, '0') & " 00000 n \n"
    result.add "trailer\n<< /Size " & $(objects.len + 1) & " /Root 1 0 R >>\n"
    result.add "startxref\n" & $start & "\n%%EOF\n"

  proc render(list: RenderList, size: Vec2): Image =
    var scene = newRenders()
    scene.setLayer(0.ZLevel, list)
    let ctx = newSoftwareContext(workers = 1)
    let renderer = newFigRenderer(ctx)
    renderer.renderFrame(scene, size, clearColor = color(0, 0, 0, 0))
    ctx.readPixels(rect(0, 0, size.x, size.y), false)

  proc pageList(
      contents: string,
      image = DefaultImage,
      font = DefaultFont,
      extraObjects: seq[string] = @[],
  ): tuple[page: PdfPageResource, list: RenderList] =
    let doc = newPdfDocument(fixture(contents, image, font, extraObjects))
    result.page = doc.renderPdfPage(0, longEdge = 100)
    discard result.list.addPdfPage(rect(0, 0, 100, 60), result.page)

  proc renderPage(contents: string, image = DefaultImage): Image =
    let page = pageList(contents, image)
    render(page.list, vec2(100, 60))

  suite "PDF drawing layers":
    test "keeps FigDraw text in paint order and clips it at a scaled target":
      var doc = newPdfDocument(fixture())
      check doc.pageCount == 2
      check doc.pageSize(0) == vec2(100, 60)
      let face = loadTypeface("Ubuntu.ttf")
      var calls = 0
      let page = doc.renderPdfPage(
        0,
        longEdge = 100,
        resolveFont = proc(family: string, size: float32): FontRef =
          inc calls
          check family == "Helvetica"
          check size == 14
          fontRef(face, size),
      )
      check calls == 1
      check page.pixelSize == ivec2(100, 60)
      doc = nil
      var list: RenderList
      let parent = list.addRoot(Fig(kind: nkTransform))
      check list.addPdfPage(rect(6, 8, 200, 120), page, parent).int == 1
      check list.nodes[1].parent.int == parent.int
      require list.nodes.len == 7
      check list.nodes[2].kind == nkImage
      require list.nodes[5].kind == nkText
      check list.nodes[5].textLayout.fonts.len != 0
      check hasFont(list.nodes[5].textLayout.fonts[0].fontId)
      check list.nodes[6].kind == nkImage

      let image = render(list, vec2(216, 136))
      check image[16, 20] == rgbx(0, 0, 255, 255)
      check image[57, 48] == rgbx(0, 255, 0, 255)
      check image[8, 124] == rgbx(255, 255, 255, 255)
      check image[160, 92].r > 240
      check image[160, 124].b > 240
      var ink = 0
      for y in 8 ..< 68:
        for x in 6 ..< 206:
          if image[x, y].r > 80:
            inc ink
            check x in 46 ..< 118
      check ink > 25

    test "changes native glyph origins without stretching glyph ink":
      const start = "BT /F1 14 Tf 1 0 0 1 10 20 Tm 50 Tz "
      let normal = renderPage(start & "(A) Tj ET")
      let spaced = renderPage(start & "20 Tc (A) Tj ET")
      check normal.data.anyIt(it.r < 128)
      check normal.data == spaced.data

      let normalPage = pageList(start & "(A A) Tj (A) Tj ET")
      let spacedPage = pageList(start & "20 Tc 12 Tw (A A) Tj (A) Tj ET")
      let normalNodes = normalPage.list.nodes
      let spacedNodes = spacedPage.list.nodes
      require normalNodes.len == 5
      require spacedNodes.len == 5
      let normalTransform = normalNodes[1].transform
      let spacedTransform = spacedNodes[1].transform
      check normalTransform.matrix[0, 0] == spacedTransform.matrix[0, 0]
      let normalGlyphs = normalNodes[2].textLayout.arrangedGlyphs
      let spacedGlyphs = spacedNodes[2].textLayout.arrangedGlyphs
      require normalGlyphs.len == 3
      require spacedGlyphs.len == 3
      check spacedNodes[2].textLayout.lines.len == 1
      check spacedNodes[2].screenBox.h == spacedNodes[4].screenBox.h
      check spacedNodes[2].screenBox.h > 0
      check spacedGlyphs[0].pos.x == normalGlyphs[0].pos.x
      let glyphShift =
        (spacedGlyphs[2].pos.x - normalGlyphs[2].pos.x) * spacedTransform.matrix[0, 0]
      check abs(glyphShift - 26) < 0.001
      let nextShift =
        spacedNodes[3].transform.translation.x - normalNodes[3].transform.translation.x
      check abs(nextShift - 36) < 0.001

    test "uses individual PDF widths for glyph origins and keeps the glyph scale":
      const
        font =
          "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica" &
          " /FirstChar 65 /LastChar 66 /Widths [100 900] >>"
        start = "BT /F1 20 Tf 1 0 0 1 10 20 Tm "
      for (spacing, horizontal, secondOrigin, followingOrigin) in [
        ("", 1'f32, 12'f32, 30'f32), ("50 Tz 4 Tc ", 0.5'f32, 13'f32, 24'f32)
      ]:
        let joined = pageList(start & spacing & "(AB) Tj (A) Tj ET", font = font)
        let split = pageList(start & spacing & "(A) Tj (B) Tj (A) Tj ET", font = font)
        let joinedNodes = joined.list.nodes
        let splitNodes = split.list.nodes
        require joinedNodes.len == 5
        require splitNodes.len == 7
        require joinedNodes[2].kind == nkText
        require splitNodes[4].kind == nkText
        let joinedTransform = joinedNodes[1].transform
        let splitTransform = splitNodes[3].transform
        let glyphs = joinedNodes[2].textLayout.arrangedGlyphs
        require glyphs.len == 2
        check joinedTransform.matrix[0, 0] == horizontal
        check splitTransform.matrix[0, 0] == horizontal
        check splitTransform.translation.x == secondOrigin
        let glyphOrigin = joinedTransform.translation.x + glyphs[1].pos.x * horizontal
        check abs(glyphOrigin - secondOrigin) < 0.001
        check joinedNodes[3].transform.translation.x == followingOrigin
        check splitNodes[5].transform.translation.x == followingOrigin
        let joinedImage = render(joined.list, vec2(100, 60))
        let splitImage = render(split.list, vec2(100, 60))
        check joinedImage.data.anyIt(it.r < 128)
        check joinedImage.data == splitImage.data

    test "keeps relative positions when one PDF code maps to multiple glyphs":
      const
        font =
          "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica" &
          " /FirstChar 65 /LastChar 66 /Widths [100 900] /ToUnicode 10 0 R >>"
        cmap = """
          begincmap
          1 begincodespacerange
          <00> <FF>
          endcodespacerange
          2 beginbfchar
          <41> <00410042>
          <42> <0043>
          endbfchar
          endcmap
        """
        start = "BT /F1 20 Tf 1 0 0 1 10 20 Tm "
      let joined =
        pageList(start & "(AB) Tj ET", font = font, extraObjects = @[stream(cmap)])
      let split = pageList(
        start & "(A) Tj (B) Tj ET", font = font, extraObjects = @[stream(cmap)]
      )
      require joined.list.nodes.len == 3
      require split.list.nodes.len == 5
      let joinedGlyphs = joined.list.nodes[2].textLayout.arrangedGlyphs
      let firstCodeGlyphs = split.list.nodes[2].textLayout.arrangedGlyphs
      require joinedGlyphs.len == 3
      require firstCodeGlyphs.len == 2
      check joinedGlyphs[0].pos.x == firstCodeGlyphs[0].pos.x
      check joinedGlyphs[1].pos.x == firstCodeGlyphs[1].pos.x
      check joinedGlyphs[1].pos.x > joinedGlyphs[2].pos.x
      check abs(joinedGlyphs[2].pos.x - 2) < 0.001

    test "retains and renders an embedded TrueType font after releasing the PDF":
      const
        embedded = staticRead("../examples/fonts/FiraCode-wght.ttf")
        font =
          "<< /Type /Font /Subtype /TrueType /BaseFont /FiraCode" &
          " /FontDescriptor 10 0 R /FirstChar 65 /LastChar 66 /Widths [600 600] >>"
      let page = pageList(
        "BT /F1 20 Tf 1 0 0 1 10 20 Tm (AB) Tj ET",
        font = font,
        extraObjects = @[
          "<< /Type /FontDescriptor /FontName /FiraCode /FontFile2 11 0 R >>",
          stream(
            compress(embedded, dataFormat = dfZlib),
            "/Filter /FlateDecode /Length1 " & $embedded.len,
          ),
        ],
      )
      let nodes = page.list.nodes
      require nodes.len == 3
      require nodes[2].kind == nkText
      require nodes[2].textLayout.fonts.len > 0
      let retainedFont = getFigFont(nodes[2].textLayout.fonts[0].fontId)
      check getTypefaceSource(retainedFont.typefaceId).data == embedded
      let image = render(page.list, vec2(100, 60))
      check image.data.countIt(it.r < 128) > 25

    test "clips text equally for a rectangle operator and a closed line path":
      const text = "BT /F1 18 Tf 1 0 0 1 10 20 Tm (ABCABC) Tj ET"
      let unclipped = renderPage(text)
      let rectangle = renderPage("14 18 20 20 re W n " & text)
      let lines = renderPage("14 18 m 34 18 l 34 38 l 14 38 l h W n " & text)
      check rectangle.data == lines.data
      check rectangle.data != unclipped.data
      check rectangle.data.anyIt(it.r < 128)
      expect PdfError:
        discard pageList("14 18 m 34 18 l 28 38 l 14 38 l h W n " & text)

    test "applies grayscale and RGB JPEG decode ranges":
      for (jpeg, space, decodeArray, expected) in [
        (BlackGrayJpeg, "DeviceGray", "", rgbx(0, 0, 0, 255)),
        (BlackGrayJpeg, "DeviceGray", " /Decode [1 0]", rgbx(255, 255, 255, 255)),
        (BlackRgbJpeg, "DeviceRGB", " /Decode [0 1 0 1 0 1]", rgbx(0, 0, 0, 255)),
        (
          BlackRgbJpeg,
          "DeviceRGB",
          " /Decode [1 0 0.25 0.75 0 1]",
          rgbx(255, 64, 0, 255),
        ),
      ]:
        let image = stream(
          base64.decode(jpeg.splitLines().join("")),
          "/Type /XObject /Subtype /Image /Width 2 /Height 2 /BitsPerComponent 8" &
            " /Filter /DCTDecode /ColorSpace /" & space & decodeArray,
        )
        check renderPage("100 0 0 60 0 0 cm /Im Do", image)[50, 30] == expected

    test "applies a translucent image's clip coverage once":
      const clip = "10 10 m 90 10 l 10 50 l h W n /Half gs "
      let black = stream(
        "\x00",
        "/Type /XObject /Subtype /Image /Width 1 /Height 1 /BitsPerComponent 8" &
          " /ColorSpace /DeviceGray",
      )
      let image = renderPage(clip & "100 0 0 60 0 0 cm /Im Do", black)
      let solid = renderPage(clip & "0 0 100 60 re f")
      check solid[20, 40] == rgbx(127, 127, 127, 255)
      check solid[30, 20].r in 128'u8 .. 254'u8
      check solid[70, 20] == rgbx(255, 255, 255, 255)
      for (x, y) in [(20, 40), (30, 20), (70, 20)]:
        check image[x, y] == solid[x, y]

    test "continues a zero-phase dash pattern across path segments":
      const dash = "[10 10] 0 d 4 w 10 30 m "
      let single = renderPage(dash & "80 30 l S")
      let split = renderPage(dash & "25 30 l 80 30 l S")
      check single[15, 30] == rgbx(0, 0, 0, 255)
      check single[26, 30] == rgbx(255, 255, 255, 255)
      check single.data == split.data

    test "draws zero-length round dashes as dots":
      let image = renderPage("[0 8] 0 d 1 J 4 w 10 30 m 75 30 l S")
      check image[10, 30] == rgbx(0, 0, 0, 255)
      check image[14, 30] == rgbx(255, 255, 255, 255)
      check image[18, 30] == rgbx(0, 0, 0, 255)

    test "uses the rotated crop and clips a nested form to its box":
      let directory = createTempDir("figdraw-pdf-", "")
      defer:
        removeDir(directory)
      let filePath = directory / "example.pdf"
      writeFile(filePath, fixture())
      let doc = openPdfDocument(filePath)
      check doc.pageSize(1) == vec2(40, 60)
      let page = doc.renderPdfPage(1, longEdge = 60)
      var list: RenderList
      list.addPdfPage(rect(0, 0, 40, 60), page)
      let image = render(list, vec2(40, 60))
      check image[8, 8] == rgbx(255, 128, 0, 255)
      check image[25, 8] == rgbx(255, 255, 255, 255)
      check image[8, 25] == rgbx(255, 255, 255, 255)

    test "reports invalid PDF input and page requests":
      expect PdfError:
        discard newPdfDocument("Invalid document")
      let doc = newPdfDocument(fixture())
      expect PdfError:
        discard doc.pageSize(2)
      expect PdfError:
        discard doc.renderPdfPage(0, longEdge = MaxPdfPageLongEdge + 1)
else:
  suite "PDF drawing layers":
    test "requires the Atlas pdf feature":
      skip()
