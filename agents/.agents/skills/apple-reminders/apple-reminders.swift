// Apple Reminders CLI that prints JSON. Built by build.sh.
// The URL field and subtasks shown in Reminders.app live in private ReminderKit, so they are read and written there.
import EventKit
import Foundation

let usage = """
  usage: apple-reminders lists
         apple-reminders list [--list NAME]... [--incomplete] [--overdue] [--today] [--search TEXT]
         apple-reminders add --title TEXT [--parent ID] [FIELDS]
         apple-reminders edit ID [--title TEXT] [FIELDS]
         apple-reminders complete ID

  lists     every list with its incomplete count
  list      reminders as a JSON array, sorted by due date (undated last)
    --list NAME    only this list (repeatable)
    --incomplete   skip completed reminders (much faster on big lists)
    --overdue      incomplete and due before now (date-only: before today)
    --today        due today; with --overdue, either one
    --search TEXT  case-insensitive substring of the title
  add       create a reminder and print it as JSON
    --parent ID    create it as a subtask of reminder ID, in the parent's list
  edit      change the given fields of reminder ID and print it
  complete  mark reminder ID completed and print it

  FIELDS
    --list NAME                 target list (add: default list when omitted)
    --due "YYYY-MM-DD[ HH:mm]"  local time; date-only stays date-only; a time adds an alert
    --notes TEXT
    --url URL                   the URL field shown in Reminders.app
    --priority none|low|medium|high
    --flagged

  ID is the "id" field printed by list, add and edit; "parent" and "subtasks" hold IDs too.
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

let commands = ["lists", "list", "add", "edit", "complete"]
var args = Array(CommandLine.arguments.dropFirst())
if let first = args.first, ["-h", "--help"].contains(first) {
  print(usage)
  exit(0)
}
guard let command = args.first, commands.contains(command) else { fail(usage, code: 64) }
args.removeFirst()

var targetID: String?
if command == "edit" || command == "complete" {
  guard let id = args.first, !id.hasPrefix("-") else { fail("\(command) needs a reminder ID", code: 64) }
  targetID = id
  args.removeFirst()
}

var listNames: [String] = []
var incompleteOnly = false
var overdue = false
var today = false
var search: String?
var title: String?
var dueText: String?
var notes: String?
var urlText: String?
var priorityText: String?
var setFlagged = false
var parentID: String?

let readFlags: Set = ["--incomplete", "--overdue", "--today", "--search"]
let writeFlags: Set = ["--title", "--due", "--notes", "--url", "--priority", "--flagged"]

func value(_ flag: String) -> String {
  guard !args.isEmpty else { fail("\(flag) needs a value", code: 64) }
  return args.removeFirst()
}

while !args.isEmpty {
  let flag = args.removeFirst()
  if flag == "-h" || flag == "--help" {
    print(usage)
    exit(0)
  }
  let allowed =
    flag == "--list" ? command != "lists" && command != "complete"
    : readFlags.contains(flag) ? command == "list"
    : writeFlags.contains(flag) ? command == "add" || command == "edit"
    : flag == "--parent" ? command == "add"
    : false
  if !allowed { fail("unknown argument for \(command): \(flag)\n\(usage)", code: 64) }
  switch flag {
  case "--list": listNames.append(value(flag))
  case "--search": search = value(flag)
  case "--incomplete": incompleteOnly = true
  case "--overdue": overdue = true
  case "--today": today = true
  case "--title": title = value(flag)
  case "--due": dueText = value(flag)
  case "--notes": notes = value(flag)
  case "--url": urlText = value(flag)
  case "--priority": priorityText = value(flag)
  case "--parent": parentID = value(flag)
  default: setFlagged = true  // --flagged
  }
}
if overdue || today { incompleteOnly = true }
if command != "list" && listNames.count > 1 { fail("--list takes one name for \(command)", code: 64) }
if command == "add" && (title ?? "").isEmpty { fail("add needs --title", code: 64) }

let priorityValue = ["none": 0, "high": 1, "medium": 5, "low": 9]
let priorityName = [0: "none", 1: "high", 5: "medium", 9: "low"]
if let p = priorityText, priorityValue[p] == nil { fail("--priority must be none, low, medium or high", code: 64) }

var url: URL?
if let u = urlText {
  guard let parsed = URL(string: u), parsed.scheme != nil else { fail("--url is not a URL: \(u)", code: 64) }
  url = parsed
}

let cal = Calendar.current

// Date-only input yields year/month/day components only, so Reminders shows it as an all-day item.
func parseDue(_ text: String) -> DateComponents {
  let f = DateFormatter()
  f.locale = Locale(identifier: "en_US_POSIX")
  f.timeZone = .current
  for (format, units) in [
    ("yyyy-MM-dd HH:mm", Set<Calendar.Component>([.year, .month, .day, .hour, .minute])),
    ("yyyy-MM-dd", Set<Calendar.Component>([.year, .month, .day])),
  ] {
    f.dateFormat = format
    if let date = f.date(from: text) {
      var comps = cal.dateComponents(units, from: date)
      if units.contains(.hour) { comps.timeZone = .current }
      return comps
    }
  }
  fail("--due must be YYYY-MM-DD or \"YYYY-MM-DD HH:mm\": \(text)", code: 64)
}
let due = dueText.map(parseDue)

// MARK: - Access

var store = EKEventStore()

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

// MARK: - ReminderKit bridge (URL attachment, flagged, subtasks)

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

func call(_ object: AnyObject, _ selector: String, _ arg: AnyObject) -> AnyObject? {
  let sel = NSSelectorFromString(selector)
  guard object.responds(to: sel) else { return nil }
  return object.perform(sel, with: arg)?.takeUnretainedValue()
}

func call(_ object: AnyObject, _ selector: String, _ arg1: AnyObject, _ arg2: AnyObject) -> AnyObject? {
  let sel = NSSelectorFromString(selector)
  guard object.responds(to: sel) else { return nil }
  return object.perform(sel, with: arg1, with: arg2)?.takeUnretainedValue()
}

// Typed IMP for selectors whose arguments or results are not objects.
func imp<T>(_ object: AnyObject, _ selector: String, as type: T.Type) -> (T, Selector)? {
  let sel = NSSelectorFromString(selector)
  guard object.responds(to: sel), let cls = object_getClass(object),
    let fn = class_getMethodImplementation(cls, sel)
  else { return nil }
  return (unsafeBitCast(fn, to: type), sel)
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

// A REMObjectID's uuid is the EventKit calendarItemIdentifier.
func uuidString(_ objectID: AnyObject?) -> String? {
  guard let objectID, let uuid = call(objectID, "uuid") else { return nil }
  return (uuid as? NSUUID)?.uuidString
}

let hasParent = NSClassFromString("REMReminder").map { class_getProperty($0, "parentReminderID") != nil } ?? false

func parentOf(_ rem: NSObject) -> String? {
  hasParent ? uuidString(rem.value(forKey: "parentReminderID") as AnyObject?) : nil
}

struct RemError: Error { let message: String }

// A REMSaveRequest updating a fresh copy of reminder, and that update's change item.
func remUpdate(_ reminder: EKReminder) throws -> (request: AnyObject, change: AnyObject) {
  guard let rem = remReminder(reminder), let objectID = call(rem, "objectID") else {
    throw RemError(message: "REMReminder not reachable from EKReminder")
  }
  guard let storeClass = NSClassFromString("REMStore") as AnyObject?,
    let requestClass = NSClassFromString("REMSaveRequest") as AnyObject?,
    let storeAlloc = call(storeClass, "alloc"),
    let (initStore, initStoreSel) = imp(
      storeAlloc, "initUserInteractive:",
      as: (@convention(c) (AnyObject, Selector, Bool) -> AnyObject?).self),
    let remStore = initStore(storeAlloc, initStoreSel, false)
  else { throw RemError(message: "ReminderKit classes missing") }

  typealias FetchFn = @convention(c) (
    AnyObject, Selector, AnyObject, AutoreleasingUnsafeMutablePointer<NSError?>?
  ) -> AnyObject?
  var error: NSError?
  guard let (fetchFn, fetchSel) = imp(remStore, "fetchReminderWithObjectID:error:", as: FetchFn.self),
    let fresh = fetchFn(remStore, fetchSel, objectID, &error)
  else { throw RemError(message: "fetch REMReminder failed: \(error?.localizedDescription ?? "nil")") }

  guard let requestAlloc = call(requestClass, "alloc"),
    let request = call(requestAlloc, "initWithStore:", remStore),
    let change = call(request, "updateReminder:", fresh)
  else { throw RemError(message: "REMSaveRequest setup failed") }
  return (request, change)
}

func remCommit(_ request: AnyObject) throws {
  typealias SaveFn = @convention(c) (AnyObject, Selector, AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool
  guard let (save, saveSel) = imp(request, "saveSynchronouslyWithError:", as: SaveFn.self) else {
    throw RemError(message: "saveSynchronouslyWithError: missing")
  }
  var error: NSError?
  if !save(request, saveSel, &error) {
    throw RemError(message: "save failed: \(error?.localizedDescription ?? "nil")")
  }
}

// Replace the URL attachment and/or set flagged through a REMSaveRequest; returns an error or nil.
func remSave(_ reminder: EKReminder, url: URL?, flag: Bool) -> String? {
  do {
    let (request, change) = try remUpdate(reminder)
    if let url {
      guard let urlClass = NSClassFromString("REMURLAttachment"),
        let ctx = call(change, "attachmentContext"),
        let (ofClass, ofClassSel) = imp(
          ctx, "attachmentsOfClass:", as: (@convention(c) (AnyObject, Selector, AnyClass) -> AnyObject?).self)
      else { return "attachmentContext missing" }
      for old in ofClass(ctx, ofClassSel, urlClass) as? [AnyObject] ?? [] {
        _ = call(ctx, "removeAttachment:", old)
      }
      guard call(ctx, "addURLAttachmentWithURL:", url as NSURL) != nil else {
        return "addURLAttachmentWithURL: failed"
      }
    }
    if flag {
      guard let ctx = call(change, "flaggedContext"),
        let (setFlag, setFlagSel) = imp(
          ctx, "setFlagged:", as: (@convention(c) (AnyObject, Selector, Int) -> Void).self)
      else { return "flaggedContext missing" }
      setFlag(ctx, setFlagSel, 1)
    }
    try remCommit(request)
    return nil
  } catch let e as RemError {
    return e.message
  } catch {
    return error.localizedDescription
  }
}

// Create a subtask of parent with only a title; returns the new reminder's EventKit identifier.
func remAddSubtask(to parent: EKReminder, title: String) throws -> String {
  let (request, change) = try remUpdate(parent)
  guard let ctx = call(change, "subtaskContext"),
    let child = call(request, "addReminderWithTitle:toReminderSubtaskContextChangeItem:", title as NSString, ctx),
    let id = uuidString(call(child, "objectID"))
  else { throw RemError(message: "addReminderWithTitle:toReminderSubtaskContextChangeItem: failed") }
  try remCommit(request)
  return id
}

// MARK: - Output

let iso = ISO8601DateFormatter()
iso.timeZone = .current
iso.formatOptions = [.withInternetDateTime]
let dayFormat = DateFormatter()
dayFormat.dateFormat = "yyyy-MM-dd"

struct Item {
  let reminder: EKReminder
  let due: Date?
  let allDay: Bool

  init(_ r: EKReminder) {
    let comps = r.dueDateComponents
    reminder = r
    due = comps.flatMap { cal.date(from: $0) }
    allDay = comps != nil && comps?.hour == nil
  }
}

func json(_ item: Item) -> [String: Any] {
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
  if let parent = rem.flatMap(parentOf) { d["parent"] = parent }
  return d
}

// MARK: - Fetch

func calendar(named name: String) -> EKCalendar {
  let all = store.calendars(for: .reminder)
  guard let c = all.first(where: { $0.title == name }) else {
    fail("no such list: \(name); have: " + all.map(\.title).joined(separator: ", "))
  }
  return c
}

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

// MARK: - Write commands

if command == "add" || command == "edit" || command == "complete" {
  let r: EKReminder
  if let targetID {
    guard let found = store.calendarItem(withIdentifier: targetID) as? EKReminder else {
      fail("no reminder with id \(targetID)")
    }
    r = found
  } else if let parentID {
    guard let parent = store.calendarItem(withIdentifier: parentID) as? EKReminder else {
      fail("no reminder with id \(parentID)")
    }
    if let name = listNames.first, name != parent.calendar.title {
      fail("a subtask stays in its parent's list (\(parent.calendar.title)); drop --list", code: 64)
    }
    let childID: String
    do { childID = try remAddSubtask(to: parent, title: title!) } catch let e as RemError {
      fail("subtask create failed: \(e.message)")
    } catch { fail("subtask create failed: \(error.localizedDescription)") }
    // This store predates the ReminderKit write; a new one sees the subtask.
    store = EKEventStore()
    guard let made = store.calendarItem(withIdentifier: childID) as? EKReminder else {
      fail("subtask \(childID) created but not visible to EventKit")
    }
    r = made
  } else {
    r = EKReminder(eventStore: store)
    guard let c = listNames.first.map(calendar(named:)) ?? store.defaultCalendarForNewReminders() else {
      fail("no default Reminders list; pass --list")
    }
    r.calendar = c
  }

  if command == "complete" {
    r.isCompleted = true
  } else {
    if let title { r.title = title }
    if let name = listNames.first { r.calendar = calendar(named: name) }
    if let notes { r.notes = notes }
    if let p = priorityText { r.priority = priorityValue[p]! }
    if let due {
      r.dueDateComponents = due
      r.alarms?.forEach(r.removeAlarm)
      if due.hour != nil, let date = cal.date(from: due) { r.addAlarm(EKAlarm(absoluteDate: date)) }
    }
  }
  do { try store.save(r, commit: true) } catch { fail("save failed: \(error.localizedDescription)") }

  var urlField: String?
  if url != nil || setFlagged {
    if let problem = remSave(r, url: url, flag: setFlagged) {
      guard let url else { fail("set flagged failed: \(problem)") }
      // Reminders.app ignores EKReminder.url, so the link also goes into notes where the user sees it.
      FileHandle.standardError.write("ReminderKit write failed (\(problem)); URL put in notes\n".data(using: .utf8)!)
      r.url = url
      let existing = r.notes ?? ""
      if !existing.contains(url.absoluteString) {
        r.notes = existing.isEmpty ? url.absoluteString : existing + "\n" + url.absoluteString
      }
      do { try store.save(r, commit: true) } catch { fail("save failed: \(error.localizedDescription)") }
      urlField = "notes-fallback"
    } else if url != nil {
      urlField = "reminderkit"
    }
  }

  // A fresh store reads back what ReminderKit saved instead of the cached EKReminder.
  let reader = EKEventStore()
  guard let saved = reader.calendarItem(withIdentifier: r.calendarItemIdentifier) as? EKReminder else {
    fail("saved reminder \(r.calendarItemIdentifier) not found on read-back")
  }
  var out = json(Item(saved))
  if let urlField { out["urlField"] = urlField }
  printJSON(out)
  exit(0)
}

// MARK: - Read commands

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

let now = Date()
let startOfToday = cal.startOfDay(for: now)
let startOfTomorrow = cal.date(byAdding: .day, value: 1, to: startOfToday)!

var items: [Item] = fetch(predicate).map(Item.init)
var subtasks: [String: [String]] = [:]
for item in items {
  if let rem = remReminder(item.reminder), let parent = parentOf(rem) {
    subtasks[parent, default: []].append(item.reminder.calendarItemIdentifier)
  }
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

printJSON(
  items.map { item in
    var d = json(item)
    if let ids = subtasks[item.reminder.calendarItemIdentifier] { d["subtasks"] = ids }
    return d
  })
