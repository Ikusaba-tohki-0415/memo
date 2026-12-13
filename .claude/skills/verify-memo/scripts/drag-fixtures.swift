// Writes the notes the drag bench drags (verify.sh launch --drag-fixtures, verify.sh drag-bench): a MEMO notes file
// whose `## Drag` section holds Retina-screenshot-sized pictures, a sketch and a long text note, and cases.json, which
// says what each case selects and grabs and what a drop of it must carry. Same program, same bytes.
//
//   swiftc -O -swift-version 6 -parse-as-library Sources/MemoCore/*.swift .claude/skills/verify-memo/scripts/drag-fixtures.swift \
//     -o build/verify-memo/make-drag-fixtures
//   build/verify-memo/make-drag-fixtures [--board] DIR
//
// DIR gets notes.md, attachments/, texts/ (each case's expected text) and cases.json, replacing earlier copies. The
// expectations come from MEMO's own code: the notes file is parsed with MarkdownFile, must serialize back to the same
// bytes, and each case's files and text are Board.dragContent's. The screenshots are 3 to 8 MB, like a Retina
// screenshot, because a drag's cost grows with the bytes it carries. Without --board, five notes (smallBoard); with it,
// 80 notes the size of a real board (realBoard).
import AppKit
import CryptoKit

struct Random {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
  mutating func unit() -> CGFloat { CGFloat(next() >> 11) / CGFloat(1 << 53) }
  mutating func range(_ low: CGFloat, _ high: CGFloat) -> CGFloat { low + (high - low) * unit() }
  mutating func color(alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: range(0.1, 0.9), green: range(0.1, 0.9), blue: range(0.1, 0.9), alpha: alpha)
  }
  mutating func pick<T>(_ items: [T]) -> T { items[Int(next() % UInt64(items.count))] }
}

func gray(_ white: CGFloat) -> CGColor { CGColor(srgbRed: white, green: white, blue: white, alpha: 1) }

func canvas(_ width: Int, _ height: Int) -> CGContext {
  let context = CGContext(
    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  // Top-left origin, as a screen reads.
  context.translateBy(x: 0, y: CGFloat(height))
  context.scaleBy(x: 1, y: -1)
  return context
}

func png(_ context: CGContext) -> Data {
  NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
}

/// Lines of grey bars the width of words, like text at Retina size.
func paragraph(_ context: CGContext, _ random: inout Random, x: CGFloat, y: CGFloat, width: CGFloat, lines: Int, color: CGColor) -> CGFloat {
  var top = y
  for line in 0..<lines {
    var left = x
    let right = x + width * (line == lines - 1 ? random.range(0.3, 0.8) : 1)
    while left < right - 40 {
      let word = min(random.range(30, 150), right - left)
      context.setFillColor(random.unit() < 0.06 ? CGColor(srgbRed: 0.1, green: 0.4, blue: 0.9, alpha: 1) : color)
      context.addPath(CGPath(roundedRect: CGRect(x: left, y: top, width: word, height: 18), cornerWidth: 4, cornerHeight: 4, transform: nil))
      context.fillPath()
      left += word + 14
    }
    top += 40
  }
  return top + 24
}

/// A desktop with a window: title bar, sidebar, text, a code block and a picture, then faint noise so the PNG lands
/// where a real screenshot of photos and anti-aliased text does: `noise` percent of pixels move one level per channel.
func screenshot(width: Int, height: Int, seed: UInt64, noise: Int) -> Data {
  var random = Random(state: seed)
  let context = canvas(width, height)
  let w = CGFloat(width), h = CGFloat(height)
  let desktop = CGGradient(colorsSpace: nil, colors: [random.color(), random.color(), random.color()] as CFArray, locations: [0, 0.5, 1])!
  context.drawLinearGradient(desktop, start: .zero, end: CGPoint(x: w, y: h), options: [])
  context.setFillColor(gray(0.96))
  context.fill(CGRect(x: 0, y: 0, width: w, height: 48))

  let dark = random.unit() < 0.4
  let window = CGRect(x: random.range(60, 240), y: random.range(110, 200), width: w * random.range(0.7, 0.82), height: h * random.range(0.7, 0.8))
  context.setShadow(offset: CGSize(width: 0, height: 20), blur: 60, color: gray(0).copy(alpha: 0.45))
  context.setFillColor(gray(dark ? 0.14 : 0.99))
  context.addPath(CGPath(roundedRect: window, cornerWidth: 22, cornerHeight: 22, transform: nil))
  context.fillPath()
  context.setShadow(offset: .zero, blur: 0, color: nil)
  for (index, color) in [(1.0, 0.37, 0.34), (1.0, 0.74, 0.18), (0.16, 0.79, 0.25)].enumerated() {
    context.setFillColor(CGColor(srgbRed: color.0, green: color.1, blue: color.2, alpha: 1))
    context.fillEllipse(in: CGRect(x: window.minX + 28 + CGFloat(index) * 40, y: window.minY + 26, width: 24, height: 24))
  }

  let sidebar = CGRect(x: window.minX, y: window.minY + 76, width: 480, height: window.height - 76)
  context.setFillColor(gray(dark ? 0.18 : 0.93))
  context.fill(sidebar)
  _ = paragraph(context, &random, x: sidebar.minX + 40, y: sidebar.minY + 40, width: 380, lines: 18, color: gray(dark ? 0.6 : 0.45))

  let text = gray(dark ? 0.82 : 0.2)
  var y = window.minY + 120
  let left = sidebar.maxX + 80, column = window.maxX - sidebar.maxX - 160
  y = paragraph(context, &random, x: left, y: y, width: column, lines: 6, color: text)
  let code = CGRect(x: left, y: y, width: column, height: 300)
  context.setFillColor(gray(dark ? 0.08 : 0.95))
  context.fill(code)
  y = paragraph(context, &random, x: code.minX + 30, y: code.minY + 30, width: column * 0.6, lines: 6, color: random.color()) + 20
  let picture = CGRect(x: left, y: y, width: column * random.range(0.55, 0.8), height: min(560, window.maxY - y - 280))
  let photo = CGGradient(colorsSpace: nil, colors: [random.color(), random.color(), random.color(), random.color()] as CFArray, locations: [0, 0.3, 0.7, 1])!
  context.saveGState()
  context.clip(to: picture)
  context.drawRadialGradient(
    photo, startCenter: CGPoint(x: picture.midX, y: picture.midY), startRadius: 0,
    endCenter: CGPoint(x: picture.midX, y: picture.midY), endRadius: picture.width * 0.7, options: [])
  for _ in 0..<40 {
    context.setFillColor(random.color(alpha: 0.35))
    let r = random.range(30, 220)
    context.fillEllipse(in: CGRect(x: random.range(picture.minX, picture.maxX), y: random.range(picture.minY, picture.maxY), width: r, height: r))
  }
  context.restoreGState()
  _ = paragraph(context, &random, x: left, y: picture.maxY + 40, width: column, lines: 5, color: text)

  let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
  for index in stride(from: 0, to: width * height * 4, by: 4) {
    let bits = random.next()
    guard Int(bits & 0xFF) * 100 < noise * 256 else { continue }
    for channel in 0..<3 {
      let delta = Int((bits >> (8 + channel * 16)) % 3) - 1
      pixels[index + channel] = UInt8(clamping: Int(pixels[index + channel]) + delta)
    }
  }
  return png(context)
}

/// Strokes on white, the size MEMO saves a drawing at (compare tests/fixtures/drawing-light.png, 1928x1304).
func sketch(seed: UInt64) -> Data {
  var random = Random(state: seed)
  let context = canvas(1928, 1304)
  context.setFillColor(gray(1))
  context.fill(CGRect(x: 0, y: 0, width: 1928, height: 1304))
  context.setLineCap(.round)
  context.setLineJoin(.round)
  context.setStrokeColor(gray(0.1))
  context.setLineWidth(6)
  context.stroke(CGRect(x: 220, y: 240, width: 520, height: 320))
  context.stroke(CGRect(x: 1180, y: 700, width: 480, height: 300))
  context.move(to: CGPoint(x: 740, y: 400))
  context.addCurve(to: CGPoint(x: 1180, y: 850), control1: CGPoint(x: 1000, y: 400), control2: CGPoint(x: 950, y: 850))
  context.addLines(between: [CGPoint(x: 1140, y: 815), CGPoint(x: 1180, y: 850), CGPoint(x: 1135, y: 880)])
  context.strokePath()
  for _ in 0..<14 {
    var point = CGPoint(x: random.range(150, 1750), y: random.range(150, 1150))
    context.move(to: point)
    for _ in 0..<24 {
      point.x += random.range(-40, 60)
      point.y += random.range(-30, 30)
      context.addLine(to: point)
    }
    context.setLineWidth(random.range(4, 10))
    context.setStrokeColor(random.unit() < 0.7 ? gray(0.1) : CGColor(srgbRed: 0.85, green: 0.2, blue: 0.2, alpha: 1))
    context.strokePath()
  }
  return png(context)
}

/// About 4 KB of note text in the shapes notes take: a title line, paragraphs, a list and a numbered list. The words
/// mean nothing, so the text reads as no claim.
func longText(seed: UInt64) -> String {
  var random = Random(state: seed)
  let words = """
    alpha bravo canvas delta ember field grove harbor island jetty kernel lantern meadow north orbit pillar quarry \
    river signal timber upland valley willow yonder zenith amber basin cedar dune estuary fjord glacier heath inlet
    """.split(separator: " ").map(String.init)
  func sentence() -> String {
    let count = 8 + Int(random.next() % 10)
    let body = (0..<count).map { _ in random.pick(words) }.joined(separator: " ")
    return body.prefix(1).uppercased() + body.dropFirst() + "."
  }
  func paragraph(_ sentences: Int) -> String { (0..<sentences).map { _ in sentence() }.joined(separator: " ") }
  var lines = ["Long note for the drag bench", ""]
  while lines.joined(separator: "\n").utf8.count < 4000 {
    lines += [paragraph(4), ""]
    lines += (0..<3).map { _ in "- " + sentence() } + [""]
    lines += (1...3).map { "\($0). " + sentence() } + [""]
  }
  return lines.dropLast().joined(separator: "\n")
}

/// MEMO's own serialization: a note's first line follows `- [ ] `, later lines are indented two spaces, blank lines stay empty.
func item(_ text: String) -> String {
  let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
  return (["- [ ] " + lines[0]] + lines.dropFirst().map { $0.isEmpty ? "" : "  " + $0 }).joined(separator: "\n")
}

func sha(_ data: Data) -> String { SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined() }

/// A case: the notes it selects (0-based, top to bottom), how a person selects them, and the note it grabs.
struct Case {
  var name: String
  var selected: [Int]
  var grab: Int
  /// Clicks and keys in order: "click N" (a plain click on card N), "shift-click N", "cmd-click N", or "select-all".
  var select: [String]
}

/// A board of notes: its notes top to bottom, the pictures they refer to, the cases, and a piece of each card's accessibility
/// label, which is how the bench finds a card in MEMO's lazy list.
struct Fixture {
  var notes: [String] = []
  var pictures: [(String, () -> Data)] = []
  var matches: [String] = []
  var cases: [Case] = []
}

/// The five notes the bench started with: (1) one screenshot, (2) a caption and two screenshots, (3) a sketch, (4)
/// about 4 KB of text, (5) one screenshot.
func smallBoard() -> Fixture {
  let date = "2026-12-07"
  let a = "Screenshot-\(date)-101500.png", d1 = "Screenshot-\(date)-102010.png", d2 = "Screenshot-\(date)-102011.png"
  let drawing = "Drawing-\(date)-101630.png", e = "Screenshot-\(date)-103245.png"
  return Fixture(
    notes: [
      "![](attachments/\(a))",
      "Two windows side by side before the layout fix\n\n![](attachments/\(d1))\n![](attachments/\(d2))",
      "![](attachments/\(drawing))",
      longText(seed: 6),
      "![](attachments/\(e))",
    ],
    pictures: [
      (a, { screenshot(width: 2880, height: 1800, seed: 1, noise: 15) }),
      (d1, { screenshot(width: 2880, height: 1800, seed: 3, noise: 6) }),
      (d2, { screenshot(width: 2880, height: 1800, seed: 4, noise: 30) }),
      (drawing, { sketch(seed: 2) }),
      (e, { screenshot(width: 3024, height: 1964, seed: 5, noise: 20) }),
    ],
    matches: [a, "Two windows side by side", drawing, "Long note for the drag bench", e],
    cases: [
      Case(name: "picture", selected: [0], grab: 0, select: ["click 0"]),
      Case(name: "few", selected: [0, 1, 2], grab: 0, select: ["click 0", "shift-click 2"]),
      Case(name: "all", selected: [0, 1, 2, 3, 4], grab: 0, select: ["click 0", "select-all"]),
      Case(name: "sketch", selected: [2], grab: 2, select: ["click 2"]),
      Case(name: "long-text", selected: [3], grab: 3, select: ["click 3"]),
    ])
}

/// A board the size of a real one: 80 notes, 50 of them Retina screenshots (a third of the whole screen, the rest of a
/// region, every fourth with a caption), 10 sketches, 17 short texts and 3 long ones. The cases grab cards in the
/// middle of the list, which the bench scrolls into view.
func realBoard() -> Fixture {
  var board = Fixture()
  var random = Random(state: 80)
  var shots = 0, sketches = 0, texts = 0
  let longAt: Set<Int> = [14, 39, 62]
  for index in 0..<80 {
    let time = String(format: "%02d%02d%02d", 9 + index * 37 / 3600, index * 37 / 60 % 60, index * 37 % 60)
    if longAt.contains(index) {
      board.notes.append(longText(seed: UInt64(100 + index)).replacingOccurrences(of: "Long note for the drag bench", with: "Long note \(index) for the drag bench"))
      board.matches.append("Long note \(index) for the drag bench")
      texts += 1
    } else if index % 8 == 5 {
      let name = "Drawing-2026-12-07-\(time).png"
      let seed = UInt64(200 + index)
      board.pictures.append((name, { sketch(seed: seed) }))
      board.notes.append("![](attachments/\(name))")
      board.matches.append(name)
      sketches += 1
    } else if index % 8 == 6 || index % 8 == 7 {
      let lines = 1 + Int(random.next() % 3)
      board.notes.append((["Text note \(String(format: "%02d", index)):"] + (0..<lines).map { _ in "a line of a short note" }).joined(separator: "\n"))
      board.matches.append("Text note \(String(format: "%02d", index)):")
      texts += 1
    } else {
      let name = "Screenshot-2026-12-07-\(time).png"
      let seed = UInt64(300 + index), noise = 5 + Int(random.next() % 20)
      let (width, height) = shots % 3 == 1 ? (2940, 1912) : (800 + Int(random.next() % 1600), 500 + Int(random.next() % 1100))
      board.pictures.append((name, { screenshot(width: width, height: height, seed: seed, noise: noise) }))
      board.notes.append(shots % 4 == 3 ? "Shot \(index), what the page showed\n\n![](attachments/\(name))" : "![](attachments/\(name))")
      board.matches.append(name)
      shots += 1
    }
  }
  guard shots == 50, sketches == 10, texts == 20 else { DragFixtures.fail("the board holds \(shots) shots, \(sketches) sketches, \(texts) texts") }
  board.cases = [
    Case(name: "picture", selected: [40], grab: 40, select: ["click 40"]),
    Case(name: "few", selected: [42, 43, 44], grab: 42, select: ["click 42", "shift-click 44"]),
    Case(name: "sketch", selected: [45], grab: 45, select: ["click 45"]),
    Case(name: "long-text", selected: [39], grab: 39, select: ["click 39"]),
    Case(name: "all", selected: Array(0..<80), grab: 40, select: ["click 40", "select-all"]),
  ]
  return board
}

@main
struct DragFixtures {
  static func main() throws {
    var arguments = Array(CommandLine.arguments.dropFirst())
    let real = arguments.first == "--board"
    if real { arguments.removeFirst() }
    guard let path = arguments.first else {
      print("usage: drag-fixtures [--board] DIR")
      exit(2)
    }
    let board = real ? realBoard() : smallBoard()
    let out = URL(fileURLWithPath: path)
    let fm = FileManager.default
    for name in ["notes.md", "attachments", "texts", "cases.json"] { try? fm.removeItem(at: out.appending(path: name)) }
    let attachments = out.appending(path: "attachments")
    try fm.createDirectory(at: attachments, withIntermediateDirectories: true)
    try fm.createDirectory(at: out.appending(path: "texts"), withIntermediateDirectories: true)

    for (name, make) in board.pictures {
      let data = make()
      try data.write(to: attachments.appending(path: name))
      print(String(format: "%@  %.2f MB", name, Double(data.count) / 1e6))
    }
    let text = "## Drag\n" + board.notes.map(item).joined(separator: "\n") + "\n"
    try text.write(to: out.appending(path: "notes.md"), atomically: true, encoding: .utf8)

    // The expectations, from MEMO's own parser and drag content.
    let parsed = MarkdownFile.parse(text)
    guard MarkdownFile.serialize(parsed) == text else { fail("notes.md is not in the form MEMO writes") }
    let notes = parsed.sections.first { $0.title == "Drag" }?.notes ?? []
    guard notes.count == board.notes.count else { fail("## Drag holds \(notes.count) notes, not \(board.notes.count)") }
    var json: [[String: Any]] = []
    for test in board.cases {
      let content = parsed.dragContent(test.selected.map { notes[$0].id }) { fm.fileExists(atPath: attachments.appending(path: $0.name).path) }
      let files = try content.files.map { file -> [String: Any] in
        let data = try Data(contentsOf: attachments.appending(path: file.name))
        return ["name": file.name, "size": data.count, "sha256": sha(data), "path": "attachments/\(file.name)"]
      }
      var entry: [String: Any] = ["name": test.name, "selected": test.selected, "grab": test.grab, "select": test.select, "files": files]
      if let drag = content.text {
        let textPath = "texts/\(test.name).txt"
        try drag.write(to: out.appending(path: textPath), atomically: true, encoding: .utf8)
        entry["text"] = ["length": drag.utf16.count, "sha256": sha(Data(drag.utf8)), "path": textPath]
      }
      json.append(entry)
      print("\(test.name): \(files.count) files, text \(content.text.map { "\($0.utf8.count) bytes" } ?? "none")")
    }
    let data = try JSONSerialization.data(withJSONObject: ["section": "Drag", "notes": board.matches, "cases": json], options: [.prettyPrinted, .sortedKeys])
    try data.write(to: out.appending(path: "cases.json"))
    print("wrote \(out.path)")
  }

  static func fail(_ message: String) -> Never {
    print("FAIL: \(message)")
    exit(1)
  }
}
