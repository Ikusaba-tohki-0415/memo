import Foundation
import MemoCore
import MemoEvents

private final class Results: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [String] = []
  func add(_ value: String) { lock.lock(); values.append(value); lock.unlock() }
  var all: [String] { lock.lock(); defer { lock.unlock() }; return values }
}

private let marker = "*Truncated: kept the first 50,000 of "

func checkCaptureText() {
  expectEqual(CaptureText.markdown(html: "<p>a <b>b</b></p>", plain: "a b"), "a **b**", "html wins over plain text")
  expectEqual(CaptureText.markdown(html: nil, plain: "  a b \n"), "a b", "plain text is used when there is no html, trimmed")
  expectEqual(CaptureText.markdown(html: "<div> </div>", plain: "fallback"), "fallback", "plain text is used when html converts to nothing")
  expectEqual(CaptureText.markdown(html: nil, plain: nil), "", "nothing copied gives no text")
  expectEqual(CaptureText.markdown(html: "<img src=\"x\">", plain: nil), "", "html with no text and no plain text gives no text")

  let exact = String(repeating: "a", count: CaptureText.maxCharacters)
  expectEqual(CaptureText.markdown(html: nil, plain: exact), exact, "text at the size cap is kept whole")

  let lines = (1...20_000).map { "line \($0)" }.joined(separator: "\n")
  let cut = CaptureText.markdown(html: nil, plain: lines)
  check(cut.contains("\n\n" + marker), "text over the cap ends with a visible truncation marker")
  check(cut.hasSuffix("of \(lines.count.formatted(.number.locale(Locale(identifier: "en_US")))) characters.*"), "the marker states the original length")
  check(cut.count < CaptureText.maxCharacters + 120, "truncated text stays near the cap")
  check(cut.hasPrefix("line 1\nline 2\n"), "truncation keeps the start of the text")
  let body = cut.components(separatedBy: "\n\n" + marker)[0]
  check(body.split(separator: "\n").last.map { $0.hasPrefix("line ") && Int($0.dropFirst(5)) != nil } ?? false, "truncation cuts at a line boundary when one is near")

  let words = String(repeating: "word ", count: 20_000)
  let wordCut = CaptureText.markdown(html: nil, plain: words)
  check(wordCut.contains(marker) && !wordCut.contains("  "), "text with no line breaks is cut and marked too")

  let code = (1...20_000).map { "  let x\($0) = \($0)" }.joined(separator: "\n")
  let codeCut = CaptureText.markdown(html: "<pre>\(code)</pre>", plain: nil)
  let fences = codeCut.split(separator: "\n").filter { $0 == "```" }
  expectEqual(fences.count, 2, "a code block cut by truncation is closed before the marker")
  check(codeCut.contains("```\n\n" + marker), "the truncation marker sits outside the code block")
  check(codeCut.hasPrefix("```\n  let x1 = 1\n"), "a truncated code block keeps its indentation")

  let listed = CaptureText.markdown(html: "<ul><li>a<pre>\(code)</pre></li></ul>", plain: nil)
  check(listed.contains("\n  ```\n\n" + marker), "a code block inside a list item is closed with the list item's indentation")
  let quoted = CaptureText.markdown(html: "<blockquote><pre>\(code)</pre></blockquote>", plain: nil)
  check(quoted.contains("\n> ```\n\n" + marker), "a code block inside a quote is closed with the quote prefix")

  let huge = "<p>" + String(repeating: "x", count: 4_100_000) + "</p>"
  expectEqual(CaptureText.markdown(html: huge, plain: "plain copy"), "plain copy", "html past the size limit falls back to plain text")

  let results = Results()
  let html = "<p>a <b>b</b></p><pre>  x\n  y</pre><ul><li>one</li><li>two</li></ul>"
  DispatchQueue.concurrentPerform(iterations: 12) { _ in results.add(CaptureText.markdown(html: html, plain: nil)) }
  expectEqual(Set(results.all), [CaptureText.markdown(html: html, plain: nil)], "conversion gives the same result concurrently on background threads")
  expectEqual(results.all.count, 12, "every background conversion finished")
  checkFirstResult()
  checkConversionEvents()
}

/// Each selection with HTML leaves one `memo.selection.convert`, also when the converter ends after its time ran out.
private func checkConversionEvents() {
  let folder = FileManager.default.temporaryDirectory.appending(path: "memo-convert-check-\(getpid())")
  defer { try? FileManager.default.removeItem(at: folder) }
  Events.start(EventLog(folder: folder, version: "check"))
  let tooLarge = String(repeating: "a", count: 4_000_001), slow = "<p>" + String(repeating: "<b>a</b> ", count: 20_000) + "</p>"
  let done = DispatchSemaphore(value: 0)
  Task.detached {
    _ = await CaptureText.markdown(html: "<b>a</b>", plain: "a", within: 10)
    _ = await CaptureText.markdown(html: nil, plain: "a", within: 10)
    _ = await CaptureText.markdown(html: tooLarge, plain: "a", within: 10)
    _ = await CaptureText.markdown(html: slow, plain: "a", within: 0)
    try? await Task.sleep(for: .seconds(1))
    done.signal()
  }
  done.wait()
  Events.end()
  let text = (try? String(contentsOf: folder.appending(path: OTLPLogFile.name), encoding: .utf8)) ?? ""
  let kinds = text.split(separator: "\n").filter { $0.contains("memo.selection.convert") }.map { line in
    ["conversion_timed_out", "too_large", "conversion_failed"].first { line.contains($0) } ?? (line.contains(#""stringValue":"ok""#) ? "ok" : "none")
  }
  expectEqual(kinds, ["ok", "too_large", "conversion_timed_out"], "each conversion is recorded once, with how it ended")
}
