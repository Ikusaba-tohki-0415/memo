import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import MemoCore

func checkChat() {
  checkGeminiReplies()
  checkConversation()
  checkGeminiRequest()
}

/// Replies saved from the real API with the owner's free key; the `-constructed` ones are written from the success shape
/// because the API gives them only on content it refuses.
private func checkGeminiReplies() {
  func parsed(_ name: String, status: Int) -> Result<String, ChatFailure> {
    Gemini.parse(status: status, body: Data(repoFile("tests/fixtures/gemini/\(name).json").utf8))
  }
  expectEqual(
    parsed("success", status: 200), .success("「逓減」の読み方は**「ていげん」**、意味は**「だんだん減ること」「次第に少なくなること」**です。"),
    "a real answer is its text, without the thought signature next to it")
  expectEqual(parsed("two-turn", status: 200), .success("「高齢化に伴い、生産年齢人口は逓減している。」"), "a real second answer is its text")
  expectEqual(
    parsed("thought-parts-constructed", status: 200), .success("「逓減」の読み方は**「ていげん」**、意味は「だんだん減ること」です。"),
    "an answer split into parts is joined, and a thought part is left out")
  expectEqual(parsed("blocked-safety-constructed", status: 200), .failure(.blocked("SAFETY")), "an answer stopped for safety is blocked")
  expectEqual(parsed("prompt-blocked-constructed", status: 200), .failure(.blocked("PROHIBITED_CONTENT")), "a refused question is blocked")
  expectEqual(parsed("busy-503", status: 503), .failure(.busy), "the real high-demand 503 is busy")
  expectEqual(parsed("rate-limited-429", status: 429), .failure(.rateLimited), "the real daily-limit 429 is rate limited")
  expectEqual(parsed("bad-key-400", status: 400), .failure(.badKey), "the real invalid-key 400 is a bad key")

  func parsedJSON(_ json: String, status: Int) -> Result<String, ChatFailure> { Gemini.parse(status: status, body: Data(json.utf8)) }
  let answer = #"{"candidates":[{"content":{"parts":[{"text":"cut short"}]},"finishReason":"MAX_TOKENS"}]}"#
  expectEqual(parsedJSON(answer, status: 200), .success("cut short"), "an answer cut at the token limit is still an answer")
  expectEqual(
    parsedJSON(#"{"candidates":[{"content":{"parts":[{"text":""}]},"finishReason":"STOP"}]}"#, status: 200), .failure(.blocked("no text")),
    "an answer with no text is blocked")
  expectEqual(parsedJSON("not json", status: 200), .failure(.network("HTTP 200: unreadable reply")), "an unreadable 200 is a network failure")
  expectEqual(parsedJSON(#"{"error":{"code":500,"message":"Internal error"}}"#, status: 500), .failure(.busy), "a 500 is busy")
  expectEqual(parsedJSON("", status: 401), .failure(.badKey), "a 401 is a bad key")
  expectEqual(parsedJSON(#"{"error":{"code":403,"message":"denied"}}"#, status: 403), .failure(.badKey), "a 403 is a bad key")
  let otherBadRequest = #"{"error":{"code":400,"message":"Invalid JSON payload","status":"INVALID_ARGUMENT"}}"#
  expectEqual(
    parsedJSON(otherBadRequest, status: 400), .failure(.network("HTTP 400: Invalid JSON payload")),
    "a 400 about anything but the key is a network failure with the API's message")
  let missing = HTTPURLResponse.localizedString(forStatusCode: 404)
  expectEqual(parsedJSON("<html>", status: 404), .failure(.network("HTTP 404: \(missing)")), "a reply with no error JSON names its status")
}

private func checkConversation() {
  var conversation = Conversation(quote: Quote(text: "限界効用は逓減する。", app: "Safari"))
  expectEqual(conversation.reply, .idle, "a new conversation awaits nothing")
  check(conversation.send("  読み方は？\n"), "a question is sent")
  expectEqual(conversation.messages.map(\.text), ["読み方は？"], "the question is kept without its surrounding blanks")
  expectEqual(conversation.reply, .waiting, "a sent question awaits its answer")
  check(!conversation.send("もうひとつ"), "a second question while one awaits its answer is refused")
  expectEqual(conversation.messages.count, 1, "a refused question is not kept")

  conversation.receive(.success("ていげん"))
  expectEqual(conversation.messages.map(\.role), [.user, .assistant], "an answer follows its question")
  expectEqual(conversation.messages.last?.text, "ていげん", "the answer's text is kept")
  expectEqual(conversation.reply, .idle, "after an answer the conversation awaits nothing")
  let answered = conversation
  conversation.receive(.success("late"))
  conversation.receive(.failure(.busy))
  expectEqual(conversation, answered, "a result that arrives while nothing is awaited changes nothing")
  check(!conversation.retry(), "there is nothing to retry after an answer")
  expectEqual(conversation, answered, "a refused retry changes nothing")

  check(conversation.send(" \n "), "an empty question is sent")
  expectEqual(conversation.messages.last?.text, Conversation.defaultQuestion, "an empty question asks the default question")
  conversation.receive(.failure(.busy))
  expectEqual(conversation.reply, .failed(.busy), "a failure is shown")
  expectEqual(conversation.messages.map(\.role), [.user, .assistant, .user], "a failed question is kept and gets no answer")
  let failed = conversation
  conversation.receive(.success("late"))
  expectEqual(conversation, failed, "a result after a failure, with no retry, changes nothing")
  check(conversation.retry(), "a failed question can be retried")
  expectEqual(conversation.reply, .waiting, "a retried question awaits its answer")
  expectEqual(conversation.messages, failed.messages, "a retry adds no message")
  check(!conversation.retry(), "a question that awaits its answer cannot be retried")
  conversation.receive(.success("説明"))
  expectEqual(conversation.messages.map(\.role), [.user, .assistant, .user, .assistant], "a retried question gets one answer")
  expectEqual(Set(conversation.messages.map(\.id)).count, 4, "every message has its own id")

  var replaced = Conversation()
  _ = replaced.send("最初の質問")
  replaced.receive(.failure(.busy))
  check(replaced.send("言い直した質問"), "a new question can be asked after a failure")
  expectEqual(replaced.messages.map(\.text), ["言い直した質問"], "a new question replaces the one that failed")
  expectEqual(replaced.reply, .waiting, "the new question awaits its answer")
}

private func checkGeminiRequest() {
  expectEqual(
    Gemini.endpoint(base: URL(string: "https://generativelanguage.googleapis.com")!).absoluteString,
    "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent",
    "the endpoint names the model and generateContent")

  func sent(_ conversation: Conversation) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Gemini.requestBody(conversation))) as? [String: Any] ?? [:]
  }
  func turns(_ body: [String: Any]) -> [[String]] {
    (body["contents"] as? [[String: Any]] ?? []).map { content in
      [content["role"] as? String ?? "?"] + (content["parts"] as? [[String: Any]] ?? []).map { $0["text"] as? String ?? "?" }
    }
  }

  var quoted = Conversation(quote: Quote(text: "PUT と DELETE は冪等。", app: "Google Chrome"))
  _ = quoted.send("")
  let first = sent(quoted)
  expectEqual(
    turns(first), [["user", "<selection>\nPUT と DELETE は冪等。\n</selection>\n\nこれを説明して"]],
    "the first question carries the quote")
  let system = ((first["systemInstruction"] as? [String: Any])?["parts"] as? [[String: Any]])?.first?["text"] as? String
  expectEqual(system, Gemini.system, "the system prompt goes in systemInstruction")
  let config = (first["generationConfig"] as? [String: Any])?["thinkingConfig"] as? [String: Any]
  expectEqual(config?["thinkingLevel"] as? String, "high", "the model thinks at the high level")

  quoted.receive(.success("どちらも何度送っても同じ結果になる。"))
  _ = quoted.send("GET は？")
  expectEqual(
    turns(sent(quoted)),
    [
      ["user", "<selection>\nPUT と DELETE は冪等。\n</selection>\n\nこれを説明して"],
      ["model", "どちらも何度送っても同じ結果になる。"],
      ["user", "GET は？"],
    ],
    "the answer goes back as the model's turn, and a later question carries no quote")

  var plain = Conversation()
  _ = plain.send("RFC 9110 って何？")
  expectEqual(turns(sent(plain)), [["user", "RFC 9110 って何？"]], "a question with no quote is sent as typed")
}
