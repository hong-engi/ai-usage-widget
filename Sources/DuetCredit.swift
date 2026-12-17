import Foundation

struct DuetCredit: Codable {
    static let limit = 50_000
    private static let locale = Locale(identifier: "en_US")

    let cents: Int?
    let resetsAt: Date
    let markedDepleted: Bool

    func remaining(at date: Date) -> Int? {
        date >= resetsAt ? Self.limit : cents
    }

    func isDepleted(at date: Date) -> Bool {
        date < resetsAt && (markedDepleted || cents == 0)
    }

    static func parse(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let input = trimmed.hasPrefix("$") ? String(trimmed.dropFirst()) : trimmed
        guard input.range(of: #"^(?:[0-9]{1,3}(?:\.[0-9]{0,2})?|\.[0-9]{1,2})$"#, options: .regularExpression) != nil,
              let dollars = Decimal(string: input, locale: locale),
              dollars <= Decimal(limit) / 100 else { return nil }
        return NSDecimalNumber(decimal: dollars * 100).intValue
    }

    static func dollars(_ cents: Int) -> String {
        (Decimal(cents) / 100).formatted(.currency(code: "USD").locale(locale).precision(.fractionLength(0...2)))
    }

    static func input(_ cents: Int) -> String {
        (Decimal(cents) / 100).formatted(.number.locale(locale).precision(.fractionLength(0...2)))
    }
}
