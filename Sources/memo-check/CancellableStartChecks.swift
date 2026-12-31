import Foundation
import MemoCore

/// What happened, in the order it happened, noted from any thread.
private final class Events: @unchecked Sendable {
  private let lock = NSLock()
  private var noted: [String] = []
  func note(_ event: String) { lock.withLock { noted.append(event) } }
  var all: [String] { lock.withLock { noted } }
}

/// What `operation` gives, or nil when it takes over five seconds, so that a start that never ends fails its check and
/// does not hang the run.
private func soon<T: Sendable>(_ operation: @escaping @Sendable () async -> T) -> T? {
  let ended = DispatchSemaphore(value: 0)
  let given = Given<T>()
  Task.detached {
    given.value = await operation()
    ended.signal()
  }
  return ended.wait(timeout: .now() + 5) == .success ? given.value : nil
}

private final class Given<T>: @unchecked Sendable {
  var value: T?
}

/// An actor that starts work and cancels it, as the main actor does for Ask.
private actor Desk {
  private let events: Events
  private var task: Task<Void, Never>?
  init(events: Events) { self.events = events }

  func begin(starting: DispatchSemaphore) {
    task = Task { [events] in
      let answer = try? await startedUnlessCancelled(isolation: self) { (finish: @escaping @Sendable (Result<String, any Error>) -> Void) in
        events.note("start began")
        starting.signal()
        // Long enough for the cancellation to be made meanwhile, if it can be.
        usleep(100_000)
        events.note(Task.isCancelled ? "cancelled during the start" : "start ended")
        return { finish(.failure(URLError(.cancelled))) }
      }
      events.note(answer == nil ? "no answer" : "answered")
    }
  }

  func giveUp() async {
    events.note("cancel began")
    task?.cancel()
    events.note("cancel returned")
    await task?.value
  }
}

/// The order that Ask's requests rely on: nothing starts for a cancelled task, a start and a cancellation on one actor do
/// not overlap, and a `cancel()` from elsewhere does not return while something is starting. The last two are forced here,
/// since on their own they meet too rarely to test.
func checkCancellableStart() {
  let whole = Events()
  let value = soon {
    try? await startedUnlessCancelled { finish in
      whole.note("start")
      DispatchQueue.global().async { finish(.success("answer")) }
      return { whole.note("stop") }
    }
  }
  expectEqual(value, "answer", "work that is not cancelled gives its result")
  expectEqual(whole.all, ["start"], "and is started once and not stopped")

  // As in GeminiClient, the task is cancelled after Gemini.answer looked and before the request is handed over.
  let early = Events()
  let result = soon {
    await Task {
      await Gemini.answer {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await startedUnlessCancelled { finish in
          early.note("start")
          finish(.success((200, Data(), nil)))
          return {}
        }
      }
    }.value
  }
  expectEqual(early.all, [], "a request whose task was cancelled just before is not handed over")
  check(result != nil && (try? result?.get()) == nil, "and ends with no answer")

  let shared = Events()
  let begun = DispatchSemaphore(value: 0)
  let desk = Desk(events: shared)
  Task.detached { await desk.begin(starting: begun) }
  check(begun.wait(timeout: .now() + 5) == .success, "work starts on the actor it is given")
  check(soon { await desk.giveUp() } != nil, "work given up on from that actor ends")
  expectEqual(
    shared.all, ["start began", "start ended", "cancel began", "cancel returned", "no answer"],
    "a cancellation on the actor that starts the work waits for its turn, and does not reach a start that is under way")

  let events = Events()
  let starting = DispatchSemaphore(value: 0)
  let ended = DispatchSemaphore(value: 0)
  let task = Task.detached {
    let answer = try? await startedUnlessCancelled { (finish: @escaping @Sendable (Result<String, any Error>) -> Void) in
      starting.signal()
      // The cancel is under way once the task counts as cancelled. A cancel that does not wait returns in the time after.
      let deadline = Date(timeIntervalSinceNow: 5)
      while !Task.isCancelled, Date() < deadline { usleep(100) }
      events.note(Task.isCancelled ? "cancel began" : "no cancel came")
      usleep(100_000)
      events.note("started")
      return {
        events.note("stop")
        finish(.failure(URLError(.cancelled)))
      }
    }
    if answer != nil { events.note("answered") }
    ended.signal()
  }
  check(starting.wait(timeout: .now() + 5) == .success, "work that is not cancelled yet starts")
  let cancelled = DispatchSemaphore(value: 0)
  Thread.detachNewThread {
    task.cancel()
    events.note("cancel returned")
    cancelled.signal()
  }
  check(cancelled.wait(timeout: .now() + 10) == .success, "a cancel that meets a start returns")
  check(ended.wait(timeout: .now() + 5) == .success, "and the work ends")
  expectEqual(
    events.all, ["cancel began", "started", "stop", "cancel returned"],
    "a cancel that meets a start waits for it, stops it, and only then returns")
}
