// Read-only Apple Reminders CLI that prints JSON. Built by build.sh.
// The URL field shown in Reminders.app lives in private ReminderKit, so it is read from there.
import EventKit
import Foundation

let usage = """
  usage: apple-reminders lists
         apple-reminders list [--list NAME]... [--incomplete] [--overdue] [--today] [--search TEXT]

  lists   every list with its incomplete count
  list    reminders as a JSON array, sorted by due date (undated last)
    --list NAME    only this list (repeatable)
    --incomplete   skip completed reminders (much faster on big lists)
    --overdue      incomplete and due before now (date-only: before today)
    --today        due today; with --overdue, either one
    --search TEXT  case-insensitive substring of the title
  """

func fail(_ message: String, code: Int32 = 1) -> Never {
  FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
  exit(code)
}

func printJSON(_ value: Any) {
  let data = try! JSONSerialization.data(
    withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
  FileHandle.standardOutput.write(data)
  FileHandle.standardOutput.write("\n".data(using: .utf8)!)
}

// MARK: - Arguments

var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first, ["lists", "list"].contains(command) else { fail(usage, code: 64) }
args.removeFirst()

var listNames: [String] = []
var incompleteOnly = false
var overdue = false
var today = false
var search: String?
while !args.isEmpty {
  let flag = args.removeFirst()
  switch flag {
  case "--list":
    guard !args.isEmpty else { fail("--list needs a name", code: 64) }
    listNames.append(args.removeFirst())
  case "--search":
    guard !args.isEmpty else { fail("--search needs text", code: 64) }
    search = args.removeFirst()
  case "--incomplete": incompleteOnly = true
  case "--overdue": overdue = true
  case "--today": today = true
  case "-h", "--help":
    print(usage)
    exit(0)
  default: fail("unknown argument: \(flag)\n\(usage)", code: 64)
  }
}
if overdue || today { incompleteOnly = true }

// MARK: - Access

let store = EKEventStore()

func requestAccess() {
  let status = EKEventStore.authorizationStatus(for: .reminder)
  if status == .fullAccess { return }
  if status == .denied || status == .restricted || status == .writeOnly {
    fail(
      "Reminders access denied. Grant it to the terminal app running this command in "
        + "System Settings → Privacy & Security → Reminders, then rerun.", code: 77)
  }
  let sem = DispatchSemaphore(value: 0)
  var granted = false
  store.requestFullAccessToReminders { ok, _ in
    granted = ok
    sem.signal()
  }
  if sem.wait(timeout: .now() + 60) == .timedOut {
    fail(
      "Timed out waiting for the Reminders permission prompt. Answer it, or grant access in "
        + "System Settings → Privacy & Security → Reminders, then rerun.", code: 75)
  }
  if !granted {
    fail("Reminders access not granted (System Settings → Privacy & Security → Reminders).", code: 77)
  }
}

requestAccess()

// MARK: - ReminderKit bridge (URL attachment, flagged)

let reminderKitLoaded =
  dlopen("/System/Library/PrivateFrameworks/ReminderKit.framework/ReminderKit", RTLD_NOW) != nil

func ivar(named name: String, in object: AnyObject) -> Any? {
  var cls: AnyClass? = object_getClass(object)
  while let c = cls {
    if let v = class_getInstanceVariable(c, name) { return object_getIvar(object, v) }
    cls = class_getSuperclass(c)
  }
  return nil
}

func call(_ object: AnyObject, _ selector: String) -> AnyObject? {
  let sel = NSSelectorFromString(selector)
  guard object.responds(to: sel) else { return nil }
  return object.perform(sel)?.takeUnretainedValue()
}

// EKReminder.backingObject._remObject is the REMReminder; nil if Apple changed the layout.
func remReminder(_ reminder: EKReminder) -> NSObject? {
  guard reminderKitLoaded, let backing = call(reminder, "backingObject"),
    let rem = ivar(named: "_remObject", in: backing) as? NSObject,
    let remClass = NSClassFromString("REMReminder"), rem.isKind(of: remClass)
  else { return nil }
  return rem
}

func attachmentURL(_ rem: NSObject) -> String? {
  guard let ctx = call(rem, "attachmentContext"),
    let attachments = call(ctx, "urlAttachments") as? [AnyObject],
    let first = attachments.first, let url = call(first, "url")
  else { return nil }
  return (url as? URL)?.absoluteString ?? (url as? String)
}

// flagged is a dynamic property: responds(to:) misses it, and KVC on a missing key raises.
let hasFlagged = NSClassFromString("REMReminder").map { class_getProperty($0, "flagged") != nil } ?? false

func flagged(_ rem: NSObject) -> Bool {
  hasFlagged ? (rem.value(forKey: "flagged") as? Bool ?? false) : false
}

// MARK: - Fetch

let calendars: [EKCalendar] = {
  let all = store.calendars(for: .reminder)
  if listNames.isEmpty { return all }
  let picked = all.filter { listNames.contains($0.title) }
  let missing = Set(listNames).subtracting(picked.map(\.title))
  if !missing.isEmpty {
    fail("no such list: \(missing.sorted().joined(separator: ", ")); have: "
      + all.map(\.title).joined(separator: ", "))
  }
  return picked
}()

func fetch(_ predicate: NSPredicate) -> [EKReminder] {
  let sem = DispatchSemaphore(value: 0)
  var result: [EKReminder] = []
  store.fetchReminders(matching: predicate) { reminders in
    result = reminders ?? []
    sem.signal()
  }
  sem.wait()
  return result
}

let iso = ISO8601DateFormatter()
iso.timeZone = .current
iso.formatOptions = [.withInternetDateTime]
let dayFormat = DateFormatter()
dayFormat.dateFormat = "yyyy-MM-dd"

if command == "lists" {
  let incomplete = fetch(
    store.predicateForIncompleteReminders(
      withDueDateStarting: nil, ending: nil, calendars: calendars))
  var counts: [String: Int] = [:]
  for r in incomplete { counts[r.calendar.calendarIdentifier, default: 0] += 1 }
  printJSON(
    calendars.sorted { $0.title < $1.title }.map {
      ["list": $0.title, "account": $0.source.title, "incomplete": counts[$0.calendarIdentifier] ?? 0]
    })
  exit(0)
}

let predicate =
  incompleteOnly
  ? store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: calendars)
  : store.predicateForReminders(in: calendars)

let cal = Calendar.current
let now = Date()
let startOfToday = cal.startOfDay(for: now)
let startOfTomorrow = cal.date(byAdding: .day, value: 1, to: startOfToday)!

struct Item {
  let reminder: EKReminder
  let due: Date?
  let allDay: Bool
}

var items: [Item] = fetch(predicate).map { r in
  let comps = r.dueDateComponents
  return Item(
    reminder: r, due: comps.flatMap { cal.date(from: $0) },
    allDay: comps != nil && comps?.hour == nil)
}

if let search {
  items = items.filter { ($0.reminder.title ?? "").localizedCaseInsensitiveContains(search) }
}
if overdue || today {
  items = items.filter { item in
    guard let due = item.due else { return false }
    let isOverdue = item.allDay ? due < startOfToday : due < now
    let isToday = due >= startOfToday && due < startOfTomorrow
    return (overdue && isOverdue) || (today && isToday)
  }
}
items.sort { a, b in
  switch (a.due, b.due) {
  case let (x?, y?): return x < y
  case (nil, _?): return false
  case (_?, nil): return true
  default: return (a.reminder.title ?? "") < (b.reminder.title ?? "")
  }
}

let priorityName = [0: "none", 1: "high", 5: "medium", 9: "low"]

printJSON(
  items.map { item -> [String: Any] in
    let r = item.reminder
    let rem = remReminder(r)
    var d: [String: Any] = [
      "id": r.calendarItemIdentifier,
      "title": r.title ?? "",
      "list": r.calendar.title,
      "completed": r.isCompleted,
      "priority": priorityName[r.priority] ?? String(r.priority),
      "flagged": rem.map(flagged) ?? false,
    ]
    if let due = item.due {
      d["due"] = item.allDay ? dayFormat.string(from: due) : iso.string(from: due)
    }
    if let done = r.completionDate { d["completedAt"] = iso.string(from: done) }
    if let notes = r.notes, !notes.isEmpty { d["notes"] = notes }
    if let url = rem.flatMap(attachmentURL) ?? r.url?.absoluteString { d["url"] = url }
    return d
  })
