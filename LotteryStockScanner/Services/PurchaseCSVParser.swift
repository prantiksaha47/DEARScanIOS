import Foundation

enum PurchaseCSVError: LocalizedError {
    case emptyFile
    case noValidRowsFound

    var errorDescription: String? {
        switch self {
        case .emptyFile:
            return "The selected CSV file is empty."
        case .noValidRowsFound:
            return "No valid purchase stock rows were found in the CSV."
        }
    }
}

struct PurchaseCSVParser {
    /// Parses a purchase.csv string into `[StockItem]`.
    static func parse(_ csvContent: String) throws -> [StockItem] {
        let strippedBOM = csvContent.replacingOccurrences(of: "\u{FEFF}", with: "")
        let normalized = strippedBOM
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !lines.isEmpty else {
            throw PurchaseCSVError.emptyFile
        }

        let delimiter = detectDelimiter(in: lines)
        var items: [StockItem] = []

        for line in lines {
            let cols = parseCSVRow(line, delimiter: delimiter)
            // Expect at least 15 columns for a valid SM purchase row
            guard cols.count >= 15 else { continue }

            let firstCol = cols[0].trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            // Skip header row if present
            if firstCol == "TYPE" || firstCol == "RECORD" || firstCol == "DOC" || cols[11].lowercased() == "from" {
                continue
            }

            let invoiceNo = cols[1].trimmingCharacters(in: .whitespacesAndNewlines)
            let lineNo = Int(cols[2].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            let purchaseDate = normalizeDate(cols[3])
            let schemeCode = cols[4].trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let drawCode = cols[5].trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let drawDate = normalizeDate(cols[6])
            let drawNo = cols[7].trimmingCharacters(in: .whitespacesAndNewlines)
            let groupCode = cols[8].trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let seriesNumbers = cols[9].trimmingCharacters(in: .whitespacesAndNewlines)
            let seriesLetters = cols[10].trimmingCharacters(in: .whitespacesAndNewlines)

            let fromRaw = cols[11].trimmingCharacters(in: .whitespacesAndNewlines)
            let toRaw = cols[12].trimmingCharacters(in: .whitespacesAndNewlines)
            guard let fromParsed = TicketNumberFormatter.parse(fromRaw),
                  let toParsed = TicketNumberFormatter.parse(toRaw) else {
                continue
            }

            let qtyClean = cols[13].trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "")
            let totalQty = Int(Double(qtyClean) ?? 0)
            let seriesClean = cols[14].trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "")
            let seriesCount = max(1, Int(Double(seriesClean) ?? 1))
            let rate = cols.count > 15 ? (Double(cols[15].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0) : 0
            let amount = cols.count > 16 ? (Double(cols[16].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0) : 0

            let drawTime = inferDrawTime(fromScheme: schemeCode)
            let width = max(fromParsed.width, toParsed.width)

            items.append(
                StockItem(
                    invoiceNo: invoiceNo,
                    lineNo: lineNo,
                    purchaseDate: purchaseDate,
                    schemeCode: schemeCode,
                    drawCode: drawCode,
                    drawDate: drawDate,
                    drawNo: drawNo,
                    groupCode: groupCode,
                    seriesNumbers: seriesNumbers,
                    seriesLetters: seriesLetters,
                    fromNumber: min(fromParsed.value, toParsed.value),
                    toNumber: max(fromParsed.value, toParsed.value),
                    numberWidth: width,
                    totalQty: totalQty,
                    seriesCount: seriesCount,
                    rate: rate,
                    amount: amount,
                    drawTime: drawTime
                )
            )
        }

        guard !items.isEmpty else {
            throw PurchaseCSVError.noValidRowsFound
        }

        return items
    }

    private static func detectDelimiter(in lines: [String]) -> Character {
        let sample = lines.prefix(5).joined(separator: "\n")
        let commaCount = sample.filter { $0 == "," }.count
        let semiCount = sample.filter { $0 == ";" }.count
        let tabCount = sample.filter { $0 == "\t" }.count
        if tabCount > commaCount && tabCount > semiCount { return "\t" }
        if semiCount > commaCount && semiCount > tabCount { return ";" }
        return ","
    }

    static func inferDrawTime(fromScheme schemeCode: String) -> DrawTime {
        let upper = schemeCode.uppercased()
        if upper.contains("WY") { return .morning }   // 1:00 PM
        if upper.contains("WX") { return .evening }   // 8:00 PM
        if upper.contains("SC") { return .day }       // 6:00 PM
        return .other
    }

    static func normalizeDate(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return trimmed
            .replacingOccurrences(of: "-", with: "/")
            .replacingOccurrences(of: ".", with: "/")
    }

    /// Parses a single CSV line handling double-quoted fields.
    static func parseCSVRow(_ line: String, delimiter: Character = ",") -> [String] {
        var result: [String] = []
        var current = ""
        var inQuotes = false
        let chars = Array(line)
        var i = 0

        while i < chars.count {
            let ch = chars[i]
            if ch == "\"" {
                if inQuotes && i + 1 < chars.count && chars[i + 1] == "\"" {
                    current.append("\"")
                    i += 1
                } else {
                    inQuotes.toggle()
                }
            } else if ch == delimiter && !inQuotes {
                result.append(current)
                current = ""
            } else {
                current.append(ch)
            }
            i += 1
        }
        result.append(current)
        return result
    }
}
