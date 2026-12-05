import AppKit
import MemoCore
import SwiftUI

/// The Ask panel's screenshots: the real view and model, with answers canned so no request leaves the Mac.
extension Snapshot {
  static func askStills(out: URL) throws {
    let quote = Quote(
      text: "Idempotency means that doing an operation once or many times has the same effect. HTTP PUT and DELETE are expected to be idempotent, so a client can safely retry them after a timeout without creating duplicates.",
      app: "Google Chrome")
    let answer = """
      It means **pressing the same button twice does no harm**. For example:

      - A lift's call button: pressing it again does not call a second lift.
      - `PUT /notes/7` writes the same note each time.
      - A retry after a timeout cannot create a duplicate.

      POST is the usual exception, which is why payment forms warn against submitting twice.
      """
    let stills: [(name: String, quote: Quote?, question: String, reply: Result<String, ChatFailure>?)] = [
      ("ask-answered", quote, "Explain it simply", .success(answer)),
      ("ask-waiting", quote, "", nil),
      ("ask-busy", nil, "What does idempotent mean?", .failure(.busy)),
      ("ask-no-key", quote, "Explain it simply", .failure(.noKey)),
    ]
    let renderer = Renderer(size: CGSize(width: 340 + 64, height: 560 + 64))
    for still in stills {
      let model = AskModel { _ in
        if let reply = still.reply { return reply }
        try? await Task.sleep(for: .seconds(3600))
        return .failure(.busy)
      }
      model.startOver(quote: still.quote)
      model.send(still.question)
      if still.reply != nil { spin(until: { !model.isWaiting }) }
      for dark in still.name == "ask-answered" ? [false, true] : [false] {
        renderer.show(AskStill(model: model, dark: dark))
        try renderer.png(to: out.appendingPathComponent("\(still.name)\(dark ? "-dark" : "").png"))
      }
    }
  }

  private static func spin(until done: () -> Bool) {
    let deadline = Date().addingTimeInterval(3)
    while !done(), Date() < deadline { spin(0.02) }
  }
}

struct AskStill: View {
  let model: AskModel
  let dark: Bool

  var body: some View {
    ZStack {
      Color.clear
      PanelChrome(dark: dark) { AskView(model: model) }
        .frame(width: 340, height: 560)
    }
    .environment(\.colorScheme, dark ? .dark : .light)
  }
}
