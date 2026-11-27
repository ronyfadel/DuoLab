import Foundation
import Combine

/// Everything that happens during a run, timestamped, in the order it happened. The exported
/// report carries the whole log, so a fold, a scene connecting or a session error can be lined
/// up with the step that was running.
final class EventLog: ObservableObject {
  static let shared = EventLog()

  struct Entry: Codable, Identifiable {
    var id = UUID()
    var time: Date
    var uptime: TimeInterval
    var category: String
    var message: String
    var data: [String: String]?
  }

  @Published private(set) var entries: [Entry] = []
  private let lock = NSLock()
  private var pending: [Entry] = []
  private var flushScheduled = false

  func log(_ category: String, _ message: String, _ data: [String: String]? = nil) {
    let entry = Entry(time: Date(), uptime: ProcessInfo.processInfo.systemUptime,
                      category: category, message: message, data: data)
    #if DEBUG
    print("[\(category)] \(message) \(data.map { "\($0)" } ?? "")")
    #endif
    lock.lock()
    pending.append(entry)
    let schedule = !flushScheduled
    flushScheduled = true
    lock.unlock()
    if schedule {
      DispatchQueue.main.async { self.flush() }
    }
  }

  private func flush() {
    lock.lock()
    let batch = pending
    pending.removeAll()
    flushScheduled = false
    lock.unlock()
    entries.append(contentsOf: batch)
  }

  var snapshot: [Entry] {
    flush()
    return entries
  }

  func clear() {
    entries.removeAll()
  }
}

func logEvent(_ category: String, _ message: String, _ data: [String: String]? = nil) {
  EventLog.shared.log(category, message, data)
}
