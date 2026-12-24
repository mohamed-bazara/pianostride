import Foundation

/// Exercise progress as a CSV for spreadsheet calculations.
///
/// Format deliberately chosen for German Excel/Numbers: semicolon as the separator and decimal comma (with a
/// comma as the separator, “0.85” would be split into two columns), UTF-8 with BOM (otherwise Excel would
/// display umlauts incorrectly), CRLF line endings according to RFC 4180. Text that starts with `=`, `+`,
/// `-`, or `@` gets an apostrophe prepended so that Excel does not execute it as a formula (“CSV injection”).
public enum PracticeHistoryCSV {
    public static let header = ["Date", "Time", "Session", "Type", "Skill", "Content", "Mode", "Hands",
                                "Tempo (%)", "Accuracy (%)", "Timing (%)", "Stars", "Duration (s)"]

    /// The CSV text (without BOM). Times in the `calendar` calendar (local time).
    public static func render(_ rows: [PracticeHistoryRow], calendar: Calendar = .pianostride(),
                              decimalSeparator: String = regionalDecimalSeparator) -> String {
        let separator = fieldSeparator(for: decimalSeparator)
        func cell(_ text: String) -> String { escape(text, separator: separator) }
        func number(_ value: Double) -> String { decimal(value, digits: 1, separator: decimalSeparator) }
        var lines = [header.map(cell).joined(separator: separator)]
        for row in rows {
            let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: row.startedAt)
            let date = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
            let time = String(format: "%02d:%02d:%02d", c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
            let fields = [
                date, time, row.sessionKind.displayName, row.kind.displayName,
                Skill.classify(kind: row.kind, refID: row.refID).displayName, row.refID,
                row.mode.displayName, row.hands.displayName, String(row.tempoPercent),
                number(row.accuracy * 100), number(row.timing * 100),
                String(row.stars), number(row.durationSeconds),
            ]
            lines.append(fields.map(cell).joined(separator: separator))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /// CSV data with UTF-8 BOM.
    public static func data(_ rows: [PracticeHistoryRow], calendar: Calendar = .pianostride(),
                            decimalSeparator: String = regionalDecimalSeparator) -> Data {
        Data([0xEF, 0xBB, 0xBF]) + Data(render(rows, calendar: calendar, decimalSeparator: decimalSeparator).utf8)
    }

    /// Decimal separator of the region set in macOS: a point in the UK or US, a comma in Germany.
    public static var regionalDecimalSeparator: String { Locale.current.decimalSeparator ?? "." }

    /// Where the comma is the decimal separator, spreadsheets expect a semicolon between the columns.
    static func fieldSeparator(for decimalSeparator: String) -> String { decimalSeparator == "," ? ";" : "," }

    static func decimal(_ value: Double, digits: Int, separator: String) -> String {
        guard value.isFinite else { return "" }
        return String(format: "%.\(digits)f", value).replacingOccurrences(of: ".", with: separator)
    }

    static func escape(_ field: String, separator: String) -> String {
        var text = field
        if let first = text.first, "=+-@".contains(first), Double(text.replacingOccurrences(of: ",", with: ".")) == nil {
            text = "'" + text
        }
        guard text.contains(where: { String($0) == separator || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

extension BackupService {
    /// Write the execution log (optionally limited to the start of the attempt in [start, end]) as a CSV to
    /// `url`. Unlike the other methods `async`, because the query runs through the repository. Returns the
    /// number of lines.
    ///
    /// Not written atomically: An atomic write creates an auxiliary file next to the target, and the sandbox
    /// does not have access to that file after the save dialog.
    @discardableResult
    public func exportPracticeHistoryCSV(of database: AppDatabase, to url: URL, startingAt start: Date? = nil,
                                         before end: Date? = nil, calendar: Calendar = .pianostride(),
                                         decimalSeparator: String = PracticeHistoryCSV.regionalDecimalSeparator) async throws -> Int {
        let rows = try await database.practice.history(from: start, to: end)
        do {
            try PracticeHistoryCSV.data(rows, calendar: calendar, decimalSeparator: decimalSeparator).write(to: url)
        } catch {
            throw BackupError.backupFailed("CSV export: \(error.localizedDescription)")
        }
        return rows.count
    }
}
