import Foundation

/// The app MEMO gave the keyboard back to on hiding a window. Its activation lands a moment later, and until then
/// MEMO is still in front, so a quick show must still take the keyboard and later give it back to that app.
public struct HandBack: Sendable {
  public typealias PID = Int32
  private var last: (pid: PID, at: TimeInterval)?

  public init() {}

  public mutating func handedBack(to pid: PID, at now: TimeInterval) { last = (pid, now) }

  /// Any other app came forward: the hand-back landed, or the user chose that app. Either way it is no longer on its way.
  public mutating func appCameForward(_ pid: PID, me: PID) {
    if pid != me { last = nil }
  }

  /// The hand-back still on its way: within a second, and only while MEMO is in front.
  public func pending(now: TimeInterval, front: PID?, me: PID) -> PID? {
    guard let last, now - last.at < 1, front == me else { return nil }
    return last.pid
  }

  /// The app to give the keyboard back to when MEMO takes it now: the app in front, or, while MEMO is still in front
  /// because a hand-back has not landed, that hand-back.
  public func previous(now: TimeInterval, front: PID?, me: PID) -> PID? {
    front == me ? pending(now: now, front: front, me: me) : front
  }
}

/// Whether `Activation.bringForward` asks for the keyboard for its window once more.
public enum ForwardRetry {
  /// Not once the window is hidden or has the keyboard, not once another app the user chose is in front, and not once
  /// another of MEMO's windows has the keyboard, which the user chose since.
  public static func again(visible: Bool, isKey: Bool, otherWindowIsKey: Bool, front: Int32?, me: Int32, rivals: Set<Int32>) -> Bool {
    guard visible, !(front == me && (isKey || otherWindowIsKey)) else { return false }
    return front == me || front.map(rivals.contains) == true
  }
}
