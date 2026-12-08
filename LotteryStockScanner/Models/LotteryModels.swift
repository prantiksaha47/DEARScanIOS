import Foundation

/// Draw session time inferred from scheme code (`WY`/`WX`/`SC`) or ticket header (`1.00 P.M.`, `8.00 P.M.`, `6.00 P.M.`).
enum DrawTime: String, Codable, CaseIterable, Identifiable, Hashable {
    case morning = "M"   // DEAR 1.00 P.M. (WY)
    case evening = "E"   // DEAR 8.00 P.M. (WX)
    case day = "D"       // DEAR 6.00 P.M. (SC)
    case other = "O"     // Special/bumper draws (e.g. ZD)

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .morning: return "Morning (1:00 PM)"
        case .evening: return "Evening (8:00 PM)"
        case .day: return "Day (6:00 PM)"
        case .other: return "Other"
        }
    }

    var shortLabel: String {
        switch self {
        case .morning: return "1:00 PM (M)"
        case .evening: return "8:00 PM (E)"
        case .day: return "6:00 PM (D)"
        case .other: return "Other (O)"
        }
    }

    var sortOrder: Int {
        switch self {
        case .morning: return 0
        case .evening: return 1
        case .day: return 2
        case .other: return 3
        }
    }
}

/// Configurable mapping from (drawTime, seriesCount, optional groupCode) to Type labels like M5, M10, M30, M501, M502, E504.
struct TypeMappingConfig: Codable, Equatable {
    /// Maps seriesCount (e.g. 5, 10, 30, 50, 100, 200) -> suffix ("5", "10", "30", "501", "502", "504").
    var seriesSuffixMap: [Int: String]

    /// Optional explicit overrides keyed by "<DrawTime>:<GroupCode>:<SeriesCount>" -> full Type string (e.g. "M:50A:100" -> "M502").
    var groupOverrides: [String: String]

    /// Configurable end-digit adjustment offset by seriesCount (default: 5 -> +4, 10 -> +1).
    var endDigitOffsets: [Int: Int]

    static let `default` = TypeMappingConfig(
        seriesSuffixMap: [
            5: "5",
            10: "10",
            30: "30",
            50: "501",
            100: "502",
            200: "504",
            1: "1"
        ],
        groupOverrides: [:],
        endDigitOffsets: [
            5: 4,
            10: 1
        ]
    )

    func typeCode(for drawTime: DrawTime, groupCode: String, seriesCount: Int) -> String {
        let normalizedGroup = groupCode.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let overrideKey = "\(drawTime.rawValue):\(normalizedGroup):\(seriesCount)"
        if let custom = groupOverrides[overrideKey], !custom.isEmpty {
            return custom
        }
        let groupOnlyKey = "\(drawTime.rawValue):\(normalizedGroup)"
        if let custom = groupOverrides[groupOnlyKey], !custom.isEmpty {
            return custom
        }
        let suffix = seriesSuffixMap[seriesCount] ?? "\(seriesCount)"
        return "\(drawTime.rawValue)\(suffix)"
    }

    func endOffset(for seriesCount: Int) -> Int {
        endDigitOffsets[seriesCount] ?? 0
    }

    static func typeSortRank(_ typeCode: String) -> (Int, Int, String) {
        let upper = typeCode.uppercased()
        let timeRank: Int
        if upper.hasPrefix("M") { timeRank = 0 }
        else if upper.hasPrefix("E") { timeRank = 1 }
        else if upper.hasPrefix("D") { timeRank = 2 }
        else { timeRank = 3 }

        let numPart = Int(upper.dropFirst()) ?? 9999
        return (timeRank, numPart, upper)
    }

    static let standardTypeGroups: [(title: String, codes: [String])] = [
        ("Morning (1:00 PM)", ["M5", "M10", "M30", "M501", "M502", "M504"]),
        ("Evening (8:00 PM)", ["E5", "E10", "E30", "E501", "E502", "E504"]),
        ("Day (6:00 PM)", ["D5", "D10", "D30", "D501", "D502", "D504"])
    ]

    /// Parses a Type/Item code like "M501", "E10", "D504" into (DrawTime, seriesCount).
    func parseTypeCode(_ rawCode: String) -> (drawTime: DrawTime, seriesCount: Int)? {
        let upper = rawCode.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = upper.first, let drawTime = DrawTime(rawValue: String(first)) else {
            return nil
        }
        let suffix = String(upper.dropFirst())
        if let matched = seriesSuffixMap.first(where: { $0.value.uppercased() == suffix }) {
            return (drawTime, matched.key)
        }
        switch suffix {
        case "5": return (drawTime, 5)
        case "10": return (drawTime, 10)
        case "30": return (drawTime, 30)
        case "501": return (drawTime, 50)
        case "502": return (drawTime, 100)
        case "504": return (drawTime, 200)
        case "1": return (drawTime, 1)
        default:
            if let num = Int(suffix), num > 0 {
                return (drawTime, num)
            }
            return nil
        }
    }
}

/// One row from purchase.csv representing purchased master stock.
struct StockItem: Identifiable, Codable, Hashable {
    var id: String {
        "\(invoiceNo)-\(lineNo)-\(schemeCode)-\(drawDate)-\(groupCode)-\(fromNumber)-\(toNumber)"
    }

    let invoiceNo: String
    let lineNo: Int
    let purchaseDate: String
    let schemeCode: String
    let drawCode: String
    let drawDate: String
    let drawNo: String
    let groupCode: String
    let seriesNumbers: String
    let seriesLetters: String
    let fromNumber: Int
    let toNumber: Int
    let numberWidth: Int
    let totalQty: Int
    let seriesCount: Int
    let rate: Double
    let amount: Double
    let drawTime: DrawTime

    var fromFormatted: String {
        TicketNumberFormatter.format(fromNumber, width: numberWidth)
    }

    var toFormatted: String {
        TicketNumberFormatter.format(toNumber, width: numberWidth)
    }

    var uniqueCount: Int {
        max(0, toNumber - fromNumber + 1)
    }

    func contains(start: Int, end: Int) -> Bool {
        start >= fromNumber && end <= toNumber && start <= end
    }
}

/// A contiguous unallocated ticket range left in master stock.
struct RemainingStockRange: Identifiable, Hashable {
    var id: String {
        "\(stockItem.id)-\(fromNumber)-\(toNumber)"
    }

    let stockItem: StockItem
    let typeCode: String
    let fromNumber: Int
    let toNumber: Int

    var uniqueCount: Int {
        max(0, toNumber - fromNumber + 1)
    }

    var totalTickets: Int {
        uniqueCount * stockItem.seriesCount
    }

    var fromFormatted: String {
        TicketNumberFormatter.format(fromNumber, width: stockItem.numberWidth)
    }

    var toFormatted: String {
        TicketNumberFormatter.format(toNumber, width: stockItem.numberWidth)
    }
}

/// Validation state of a parsed or edited ticket range entry.
enum EntryValidationStatus: String, Codable, Hashable {
    case verified
    case needsReview
    case overlapBlocked
    case outOfStock

    var label: String {
        switch self {
        case .verified: return "Verified"
        case .needsReview: return "Needs Review"
        case .overlapBlocked: return "Overlap Blocked"
        case .outOfStock: return "Not in Stock"
        }
    }

    var canCommit: Bool {
        self == .verified || self == .needsReview
    }
}

/// Normalized crop rectangle (top-left origin, 0...1 coordinates) locating a ticket block inside its source photo.
struct NormalizedCropRect: Codable, Hashable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    init(cgRect: CGRect) {
        let clamped = cgRect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        self.x = Double(clamped.origin.x)
        self.y = Double(clamped.origin.y)
        self.width = Double(max(0.01, clamped.size.width))
        self.height = Double(max(0.01, clamped.size.height))
    }

    var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

/// A single validated ticket range entry inside a Seller Code worksheet.
struct TicketEntry: Identifiable, Codable, Hashable {
    let id: UUID
    var typeCode: String
    var groupCode: String
    var drawTime: DrawTime
    var drawDate: String
    var rawStart: Int
    var rawEnd: Int
    var actualStart: Int
    var actualEnd: Int
    var numberWidth: Int
    var seriesCount: Int
    var endOffsetApplied: Int
    var matchedStockId: String?
    var sourcePhotoId: UUID?
    var sourceBlockNormRect: NormalizedCropRect? = nil
    var confidence: Double
    var spelledWords: String
    var status: EntryValidationStatus
    var statusMessage: String
    var createdAt: Date

    var fromFormatted: String {
        TicketNumberFormatter.format(actualStart, width: numberWidth)
    }

    var toFormatted: String {
        TicketNumberFormatter.format(actualEnd, width: numberWidth)
    }

    var rawStartFormatted: String {
        TicketNumberFormatter.format(rawStart, width: numberWidth)
    }

    var rawEndFormatted: String {
        TicketNumberFormatter.format(rawEnd, width: numberWidth)
    }

    var uniqueCount: Int {
        max(0, actualEnd - actualStart + 1)
    }

    var totalQty: Int {
        uniqueCount * max(1, seriesCount)
    }
}

/// Metadata for a photo parsed into a Seller Code.
struct ScannedPhotoRecord: Identifiable, Codable, Hashable {
    let id: UUID
    let filename: String
    let parsedAt: Date
    let parserUsed: String
    let drawDateDetected: String
    let itemCount: Int
}

/// Represents one Seller / Stockist Code (one worksheet in the Excel workbook).
struct SellerCode: Identifiable, Codable, Hashable {
    let id: UUID
    var code: String
    var stockistName: String
    var isDone: Bool
    var doneDates: Set<String> = []
    var entries: [TicketEntry]
    var photos: [ScannedPhotoRecord]
    var createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id, code, stockistName, isDone, doneDates, entries, photos, createdAt
    }

    init(
        id: UUID,
        code: String,
        stockistName: String,
        isDone: Bool,
        doneDates: Set<String> = [],
        entries: [TicketEntry],
        photos: [ScannedPhotoRecord],
        createdAt: Date
    ) {
        self.id = id
        self.code = code
        self.stockistName = stockistName
        self.isDone = isDone
        self.doneDates = doneDates
        self.entries = entries
        self.photos = photos
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        code = try container.decode(String.self, forKey: .code)
        stockistName = try container.decode(String.self, forKey: .stockistName)
        isDone = try container.decodeIfPresent(Bool.self, forKey: .isDone) ?? false
        doneDates = try container.decodeIfPresent(Set<String>.self, forKey: .doneDates) ?? []
        entries = try container.decodeIfPresent([TicketEntry].self, forKey: .entries) ?? []
        photos = try container.decodeIfPresent([ScannedPhotoRecord].self, forKey: .photos) ?? []
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }

    func isDone(forDay day: String) -> Bool {
        let normalized = PurchaseCSVParser.normalizeDate(day)
        if normalized.isEmpty { return isDone }
        return doneDates.contains(normalized)
    }

    var lineCount: Int {
        entries.count
    }

    var uniqueNosCount: Int {
        entries.reduce(0) { $0 + $1.uniqueCount }
    }

    var totalQty: Int {
        entries.reduce(0) { $0 + $1.totalQty }
    }

    var displayTitle: String {
        stockistName.isEmpty ? code : stockistName
    }
}

/// Raw parsed stack returned by QR + OCR or Gemini Vision AI before deterministic validation.
struct ParsedTicketCandidate: Identifiable, Hashable {
    let id: UUID
    var groupCode: String
    var drawTime: DrawTime
    var drawDate: String
    var rawStartText: String
    var rawEndText: String
    var spelledWordsStart: String
    var spelledWordsEnd: String
    var confidence: Double
    var notes: String
    var detectedSeriesCount: Int? = nil
    var manualTypeCode: String? = nil
    var fromVerifiedByQR: Bool = false
    var sourceBlockNormRect: NormalizedCropRect? = nil
    var isIncluded: Bool = true
    var applyEndDigitRule: Bool = true
}

/// Validated candidate ready for review & commit in ScanReviewSheet.
struct ValidatedCandidate: Identifiable, Hashable {
    let id: UUID
    var candidate: ParsedTicketCandidate
    var entry: TicketEntry
    var matchedStock: StockItem?
}

/// Persisted application settings.
struct AppSettings: Codable, Equatable {
    var geminiApiKey: String = ""
    var geminiModel: String = AppSettings.defaultGeminiModel
    var preferGeminiWhenKeyPresent: Bool = true
    var activeDrawDateFilter: String = ""   // Empty means auto/all dates
    var blockOutOfStockEntries: Bool = true
    var typeMapping: TypeMappingConfig = .default

    static let defaultGeminiModel = "gemini-3.8-flash"

    static let legacyGeminiModels: Set<String> = [
        "gemini-2.5-flash",
        "gemini-2.5-pro",
        "gemini-2.0-flash"
    ]

    static let availableGeminiModels = [
        "gemini-3.8-flash",
        "gemini-4-hydrogen",
        "gemini-4-neon",
        "gemini-4-argon",
        "gemini-3.5-flash-lite"
    ]
}

/// Root persisted state stored locally on device.
struct PersistedWorkspace: Codable {
    var stockItems: [StockItem] = []
    var stockFileName: String = ""
    var stockImportedAt: Date? = nil
    var sellerCodes: [SellerCode] = []
    var selectedCodeId: UUID? = nil
    var settings: AppSettings = AppSettings()
}

enum TicketNumberFormatter {
    static func format(_ value: Int, width: Int = 5) -> String {
        let clampedWidth = max(1, width)
        return String(format: "%0\(clampedWidth)d", max(0, value))
    }

    static func parse(_ raw: String) -> (value: Int, width: Int)? {
        let digits = raw.filter { $0.isNumber }
        guard !digits.isEmpty, let value = Int(digits) else { return nil }
        return (value, max(5, digits.count))
    }
}
