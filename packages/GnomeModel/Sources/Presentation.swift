// Pure presentation rules (reference `dueLabel`, `shortTime`, aria strings). Views format nothing themselves: a
// string a user can see comes from here or from `L10n` (rule A6). Pure functions, covered by vectors generated from
// the oracle (rule M5).
//
// MARK: Usage
//
//   let mark = Presentation.dueMark(due, status: card.status, now: gnome.clock.now)
//   Label(mark.text, systemImage: "calendar").foregroundStyle(mark.isOverdue ? danger : secondary)
//     .accessibilityLabel(mark.accessibilityLabel)            // "期限切れ 2026/12/3 14:30"
//   Text(verbatim: Presentation.dueFull(due))                  // "2026/12/3 14:30"
//   Text(verbatim: Presentation.createdText(day, today: gnome.clock.today, language: language))   // "11月30日"
//   .padding(.leading, Presentation.checklistIndent(indent))

internal import JSCompat
internal import TaskboardCore

nonisolated public enum Presentation {
  public struct DueMark: Hashable, Sendable {
    /// 今日 / 明日 / M/D / Y/M/D [+ " HH:MM"]
    public let text: String
    /// "期限 {Y/M/D[ HH:MM]}" or "期限切れ {...}"
    public let accessibilityLabel: String
    /// The core rule (`DueDate.isOverdue`): never for done.
    public let isOverdue: Bool
  }

  /// `dueLabel` (reference js:1398): days ahead = the rounded difference of local midnights; same year: M/D.
  public static func dueMark(
    _ due: DueValue, status: StatusID, now: LocalMinute, language: AppLanguage = .ja
  ) -> DueMark {
    let l10n = L10n(language)
    let ahead = civilDay(due.year, due.month, due.day) - civilDay(now.year, now.month, now.day)
    let short =
      switch ahead {
      case 0: l10n.today
      case 1: l10n.tomorrow
      default: due.year == now.year ? "\(due.month)/\(due.day)" : "\(due.year)/\(due.month)/\(due.day)"
      }
    let overdue = due.isOverdue(status: status, now: now)
    let time = due.time.map { " " + clock($0) } ?? ""
    return DueMark(
      text: short + time, accessibilityLabel: l10n.dueAccessibility(full: dueFull(due), overdue: overdue),
      isOverdue: overdue)
  }

  /// Full form for the inspector due chip: `Y/M/D` or `Y/M/D HH:MM` (no zero padding on M/D).
  public static func dueFull(_ due: DueValue) -> String {
    "\(due.year)/\(due.month)/\(due.day)" + (due.time.map { " " + clock($0) } ?? "")
  }

  private static func clock(_ time: DueValue.Time) -> String {
    (time.hour < 10 ? "0" : "") + String(time.hour) + ":" + (time.minute < 10 ? "0" : "") + String(time.minute)
  }

  /// A list row's created date in the active language (`11月30日` / `Nov 30`; another year adds it). Reads `today`, not the
  /// minute, so only the day's change re-renders it.
  public static func createdText(_ day: LocalDay, today: LocalDay, language: AppLanguage = .ja) -> String {
    L10n(language).createdShort(day, today: today)
  }

  /// `2026/11/01`: a day with the month and day padded (the Created filter's chip and range fields).
  public static func dayText(_ day: LocalDay) -> String {
    func pad(_ n: Int, _ width: Int) -> String {
      let digits = String(n)
      return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }
    return pad(day.year, 4) + "/" + pad(day.month, 2) + "/" + pad(day.day, 2)
  }

  /// Days since 1970-01-01 of a proleptic Gregorian civil date (Hinnant's algorithm): exact day differences without a
  /// Calendar, so the model stays pure and testable.
  private static func civilDay(_ year: Int, _ month: Int, _ day: Int) -> Int {
    let y = month <= 2 ? year - 1 : year
    let era = (y >= 0 ? y : y - 399) / 400
    let yoe = y - era * 400
    let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    return era * 146_097 + doe - 719_468
  }

  /// Card VoiceOver label (docs/spec/05 section 5.3): "title, TB-n, status, 優先度 p, 期限/期限切れ date, チェックリスト n/m".
  /// `now` is an autoclosure: only a card with a due reads it, so a view that passes `gnome.clock.now` depends on the
  /// minute tick only for those cards.
  public static func cardAccessibilityLabel(
    _ card: CardFacts, now: @autoclosure () -> LocalMinute, language: AppLanguage = .ja
  ) -> String {
    let l10n = L10n(language)
    var parts = [card.title, card.idText, l10n.status(card.status)]
    if let priority = card.priority { parts.append(l10n.priorityAccessibility(priority)) }
    if let due = card.due {
      parts.append(dueMark(due, status: card.status, now: now(), language: language).accessibilityLabel)
    }
    if let progress = card.checklist { parts.append(l10n.checklistProgress(progress.done, progress.total)) }
    return parts.joined(separator: ", ")
  }

  /// Checklist indent in points: min(indent, 12) x 7 (02 `.desc-task`).
  public static func checklistIndent(_ indent: Int) -> Double { Double(min(indent, 12) * 7) }

  /// `shortTime(iso)`: ja-JP `M/d HH:mm`, 24 h, in `zone` (the process zone in the app): month and day unpadded, hour and
  /// minute padded (`11/29 23:05`). A timestamp that cannot be placed is shown as stored.
  static func shortTime(_ at: Timestamp, in zone: any JSTimeZone) -> String {
    // "<year>-MM-DDTHH:MM" (the year may have more than four digits): the last 11 characters are "MM-DDTHH:MM".
    let tail = Array(JSDate.localStamp(epochMilliseconds: at.epochMilliseconds(in: zone), in: zone).string.suffix(11))
    guard tail.count == 11, let month = Int(String(tail[0..<2])), let day = Int(String(tail[3..<5])) else {
      return at.raw.string
    }
    return "\(month)/\(day) " + String(tail[6..<11])
  }

  /// UTF-16 caret offset at the END of source line `line` (description read view to edit mode; docs/adr/0002-ui-map.md
  /// row 26: a line-end caret replaces the reference's exact click-to-caret mapping): the lengths of the lines before it,
  /// plus one per "\n", plus this line's own length without a trailing "\r" (a caret cannot sit inside "\r\n").
  /// A line past the end maps to the end of the text.
  static func lineEndOffset(_ description: JSString, line: Int) -> Int {
    let ends = lineEndOffsets(description)
    return ends.indices.contains(line) ? ends[line] : description.length
  }

  /// `lineEndOffset` for every line of `description.split("\n")`, in one pass.
  static func lineEndOffsets(_ description: JSString) -> [Int] {
    let units = description.units
    var ends: [Int] = []
    var position = 0
    var lineStart = 0
    while position <= units.count {
      if position == units.count || units[position] == 0x0A {
        let carriageReturn = position > lineStart && units[position - 1] == 0x0D
        ends.append(carriageReturn ? position - 1 : position)
        lineStart = position + 1
      }
      position += 1
    }
    return ends
  }

  /// One row per source line (`descriptionLines`, fence-aware): plain lines carry their line-end caret offset, checklist
  /// lines their indent width (space 1, tab 4, NOT capped), state and text.
  static func descriptionRows(_ description: JSString) -> [DescriptionRow] {
    let ends = lineEndOffsets(description)
    return descriptionLines(description).map { line in
      switch line {
      case .text(let number, let text):
        .text(
          line: number, text: text.string,
          caretOffset: ends.indices.contains(number) ? ends[number] : description.length)
      case .task(let number, let indent, let checked, let text):
        .checkbox(line: number, indent: indent, checked: checked, text: text.string)
      }
    }
  }
}
