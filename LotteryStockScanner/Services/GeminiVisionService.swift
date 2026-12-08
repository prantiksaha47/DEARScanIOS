import Foundation
import UIKit

enum VisionParserError: LocalizedError {
    case missingApiKey
    case invalidImage
    case invalidResponse(String)
    case httpError(Int, String)

    var errorDescription: String? {
        switch self {
        case .missingApiKey:
            return "Gemini API key is not configured."
        case .invalidImage:
            return "Unable to prepare image data for parsing."
        case .invalidResponse(let detail):
            return "Parser returned unexpected response: \(detail)"
        case .httpError(let code, let detail):
            return "Gemini API error (\(code)): \(detail)"
        }
    }
}

struct GeminiParseResult {
    let candidates: [ParsedTicketCandidate]
    let rawJSON: String
    let drawDateDetected: String
}

final class GeminiVisionService {
    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 120
            config.timeoutIntervalForResource = 180
            config.waitsForConnectivity = true
            self.session = URLSession(configuration: config)
        }
    }

    func parseTicketImage(
        _ image: UIImage,
        apiKey: String,
        model: String,
        stockItems: [StockItem],
        activeDateFilter: String,
        qrBlocks: [DetectedQRBlock] = []
    ) async throws -> GeminiParseResult {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw VisionParserError.missingApiKey
        }

        let endpointString = "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent?key=\(trimmedKey)"
        guard let url = URL(string: endpointString) else {
            throw VisionParserError.invalidResponse("Invalid Gemini model URL.")
        }

        let prompt = buildPrompt(stockItems: stockItems, activeDateFilter: activeDateFilter, qrBlocks: qrBlocks)

        // First attempt: 1536px @ 0.78 (~3x smaller than 2048px@0.90, fast upload & sharp digits)
        // Automatic retry on timeout/transient failure: 1200px @ 0.72
        let attempts: [(maxDim: CGFloat, quality: CGFloat)] = [
            (1536, 0.78),
            (1200, 0.72)
        ]

        var lastError: Error = VisionParserError.invalidImage
        for (index, attempt) in attempts.enumerated() {
            guard let jpegData = ImagePreprocessor.preparedJPEGData(
                from: image,
                maxDimension: attempt.maxDim,
                quality: attempt.quality
            ) else {
                throw VisionParserError.invalidImage
            }

            do {
                return try await performParseRequest(url: url, prompt: prompt, jpegData: jpegData, qrBlocks: qrBlocks)
            } catch {
                lastError = error
                let isLast = index == attempts.count - 1
                if isLast || !shouldRetry(error) {
                    throw error
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }

        throw lastError
    }

    private func shouldRetry(_ error: Error) -> Bool {
        if let urlError = error as? URLError {
            return urlError.code == .timedOut ||
                urlError.code == .networkConnectionLost ||
                urlError.code == .cannotConnectToHost
        }
        if case let VisionParserError.httpError(code, _) = error {
            return code == 429 || code == 500 || code == 502 || code == 503 || code == 504
        }
        return false
    }

    private func performParseRequest(url: URL, prompt: String, jpegData: Data, qrBlocks: [DetectedQRBlock]) async throws -> GeminiParseResult {
        let base64Image = jpegData.base64EncodedString()

        let requestBody: [String: Any] = [
            "contents": [
                [
                    "parts": [
                        ["text": prompt],
                        [
                            "inline_data": [
                                "mime_type": "image/jpeg",
                                "data": base64Image
                            ]
                        ]
                    ]
                ]
            ],
            "generationConfig": [
                "temperature": 0.0,
                "topP": 0.1,
                "maxOutputTokens": 8192,
                "responseMimeType": "application/json",
                "responseSchema": [
                    "type": "OBJECT",
                    "properties": [
                        "draw_date": ["type": "STRING"],
                        "stacks": [
                            "type": "ARRAY",
                            "items": [
                                "type": "OBJECT",
                                "properties": [
                                    "group": ["type": "STRING"],
                                    "draw_time": [
                                        "type": "STRING",
                                        "enum": ["M", "E", "D", "O"]
                                    ],
                                    "draw_date": ["type": "STRING"],
                                    "raw_start_number": ["type": "STRING"],
                                    "raw_end_number": ["type": "STRING"],
                                    "series_count": ["type": "INTEGER"],
                                    "spelled_words_start": ["type": "STRING"],
                                    "spelled_words_end": ["type": "STRING"],
                                    "confidence": ["type": "NUMBER"],
                                    "notes": ["type": "STRING"]
                                ],
                                "required": ["group", "draw_time", "raw_start_number", "raw_end_number", "confidence"]
                            ]
                        ]
                    ],
                    "required": ["stacks"]
                ]
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: requestBody)

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw VisionParserError.invalidResponse("Non-HTTP response.")
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw VisionParserError.httpError(httpResponse.statusCode, bodyText)
        }

        return try decodeGeminiResponse(data, qrBlocks: qrBlocks)
    }

    private func buildPrompt(stockItems: [StockItem], activeDateFilter: String, qrBlocks: [DetectedQRBlock]) -> String {
        let knownGroups = Array(Set(stockItems.map { $0.groupCode })).sorted()
        let relevantStock = activeDateFilter.isEmpty
            ? stockItems
            : stockItems.filter { $0.drawDate == PurchaseCSVParser.normalizeDate(activeDateFilter) }

        let stockHints = relevantStock.prefix(35).map {
            "\($0.drawTime.rawValue)|\($0.groupCode)|\($0.drawDate)|\($0.fromFormatted)-\($0.toFormatted)(\($0.seriesCount)s)"
        }.joined(separator: "\n")

        let qrHints: String
        if qrBlocks.isEmpty {
            qrHints = ""
        } else {
            let lines = qrBlocks.enumerated().map { idx, block in
                let grp = block.payload.groupCode ?? "?"
                let num = block.payload.ticketNumber ?? "?"
                let time = block.payload.drawTime?.rawValue ?? "?"
                let dt = block.payload.drawDate ?? "?"
                let pos = String(format: "(x=%.2f,y=%.2f)", block.normalizedBox.midX, block.normalizedBox.midY)
                return "Block \(idx + 1) at \(pos): QR Group=\(grp), QR From=\(num), Time=\(time), Date=\(dt)"
            }.joined(separator: "\n")
            qrHints = """

            QR-VERIFIED FRONT TICKET ANCHORS (100% exact From numbers decoded from the QR codes):
            \(lines)
            For each QR block above, you MUST keep the QR's `raw_start_number` (From) and `group` verbatim, and focus on reading ONLY the peeking BACK ticket number above that front ticket for `raw_end_number` (To)!
            """
        }

        return """
        You are an ultra-accurate lottery ticket stock OCR parser for Nagaland State DEAR Lottery tickets.
        Analyze the photo carefully and extract EVERY physical stack/bundle of tickets visible in the image.

        CRITICAL READING RULES FOR 99%+ ACCURACY:
        1. Each stack has a FRONT ticket (fully visible) and a BACK ticket peeking above it.
           - On the front ticket, the ticket code + number appears both at the top-right AND bottom-left (use both to verify!).
           - On the peeking back ticket, the number is along the top strip.
           - Format on every ticket: `<GROUP> <NUMBER>`, e.g. `69G 55550`, `62G 77330`, `86A 36390`, `55A 31493`, `97A 49462`, `34A 61365`.
        2. DOUBLE-CHECK EVERY DIGIT AGAINST THE PRINTED WORD LABELS ABOVE THE DIGITS:
           - Tickets print tiny 3-letter words directly above each digit:
             ZRO=0, ONE=1, TWO=2, TRE=3, FOR=4, FVE=5, SIX=6, SVN=7, EGT=8, NIN=9.
           - Even if a digit is slightly shadowed or partially covered, read those word labels and digit shapes together!
        3. DRAW TIME (`draw_time`) & SERIES COUNT (`series_count`):
           - `M` = `DEAR 1.00 P.M.` (usually green border)
           - `E` = `DEAR 8.00 P.M.` (usually red border)
           - `D` = `DEAR 6.00 P.M.`
           - `O` = other/special
           - `series_count`: Check the printed series strip/label or master stock reference for whether the ticket is `5`, `10`, `30`, `50`, `100`, or `200` series (e.g. `5` = 5 letters GHJKL, `10` = 10 letters ABCDEGHJKL, `30` = 30 series like 97/98/99 or 34/35/36, `50` = 50 series like 55-59 or 70-74, `100` = 100 series, `200` = 200 series).
        4. DRAW DATE (`draw_date`):
           - Read the draw date printed on the ticket (e.g. `30-11-2026` or `30.11.2026`), normalize to `DD/MM/YYYY`.
        5. DO NOT ADD +4 OR +1 YOURSELF!
           - Report the EXACT digits visibly printed on the front ticket (`raw_start_number`) and the peeking back ticket (`raw_end_number`).
           - If the stack only shows one ticket (no peeking second ticket), set `raw_end_number` equal to `raw_start_number`.
           - Keep leading zeros if present (e.g. `09000` must remain 5 digits `"09000"`).
        6. Known valid Groups from purchase.csv: \(knownGroups.isEmpty ? "None loaded" : knownGroups.joined(separator: ", "))\(qrHints)
        \(stockHints.isEmpty ? "" : "\nMaster stock reference (Time | Group | Date | From-To):\n\(stockHints)")
        """
    }

    private func decodeGeminiResponse(_ data: Data, qrBlocks: [DetectedQRBlock]) throws -> GeminiParseResult {
        struct APIResponse: Decodable {
            struct Candidate: Decodable {
                struct Content: Decodable {
                    struct Part: Decodable {
                        let text: String?
                        let thought: Bool?
                    }
                    let parts: [Part]?
                }
                let content: Content?
                let finishReason: String?
            }
            let candidates: [Candidate]?
        }

        let apiResponse: APIResponse
        do {
            apiResponse = try JSONDecoder().decode(APIResponse.self, from: data)
        } catch {
            let preview = String(data: data.prefix(300), encoding: .utf8) ?? ""
            throw VisionParserError.invalidResponse("API envelope decode error: \(error.localizedDescription) | \(preview)")
        }

        guard let firstCandidate = apiResponse.candidates?.first else {
            throw VisionParserError.invalidResponse("No candidates returned by Gemini.")
        }

        let parts = firstCandidate.content?.parts ?? []
        let nonThoughtTexts = parts
            .filter { $0.thought != true }
            .compactMap { $0.text?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard let rawText = nonThoughtTexts.last ?? parts.compactMap({ $0.text }).last else {
            let reason = firstCandidate.finishReason ?? "unknown"
            throw VisionParserError.invalidResponse("Empty response text from Gemini (finishReason: \(reason)).")
        }

        let cleanedJSON = extractJSONObjectString(from: rawText)
        guard let jsonData = cleanedJSON.data(using: .utf8),
              let rootObj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            let reason = firstCandidate.finishReason ?? "unknown"
            let preview = String(rawText.prefix(240))
            throw VisionParserError.invalidResponse("Invalid JSON (finishReason: \(reason)): \(preview)")
        }

        let globalDate = PurchaseCSVParser.normalizeDate(stringValue(rootObj["draw_date"]))
        let rawStacks = (rootObj["stacks"] as? [[String: Any]]) ?? []

        let candidates: [ParsedTicketCandidate] = rawStacks.compactMap { stack in
            let group = stringValue(stack["group"]).uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !group.isEmpty else { return nil }

            let drawTimeRaw = stringValue(stack["draw_time"]).uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
            let time = DrawTime(rawValue: drawTimeRaw) ?? .other
            let stackDate = PurchaseCSVParser.normalizeDate(stringValue(stack["draw_date"]))

            let rawStart = stringValue(stack["raw_start_number"]).filter { $0.isNumber }
            let rawEnd = stringValue(stack["raw_end_number"]).filter { $0.isNumber }
            guard !rawStart.isEmpty else { return nil }

            let parsedSeries = intValue(stack["series_count"])
            let validSeries = [5, 10, 30, 50, 100, 200, 1].contains(parsedSeries ?? -1) ? parsedSeries : nil
            let confidence = doubleValue(stack["confidence"]) ?? 0.90

            let matchedQR = qrBlocks.first { block in
                let qrNum = block.payload.ticketNumber ?? ""
                let qrGrp = block.payload.groupCode ?? ""
                return qrNum == rawStart && (qrGrp.isEmpty || qrGrp.caseInsensitiveCompare(group) == .orderedSame)
            }

            return ParsedTicketCandidate(
                id: UUID(),
                groupCode: group,
                drawTime: time,
                drawDate: stackDate.isEmpty ? globalDate : stackDate,
                rawStartText: rawStart,
                rawEndText: rawEnd.isEmpty ? rawStart : rawEnd,
                spelledWordsStart: stringValue(stack["spelled_words_start"]),
                spelledWordsEnd: stringValue(stack["spelled_words_end"]),
                confidence: min(1.0, max(0.0, confidence)),
                notes: stringValue(stack["notes"]),
                detectedSeriesCount: validSeries,
                fromVerifiedByQR: matchedQR != nil
            )
        }

        return GeminiParseResult(
            candidates: candidates,
            rawJSON: cleanedJSON,
            drawDateDetected: globalDate
        )
    }

    private func extractJSONObjectString(from text: String) -> String {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("```") {
            let lines = trimmed.components(separatedBy: .newlines)
            let filtered = lines.filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
            trimmed = filtered.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let start = trimmed.firstIndex(of: "{"),
           let end = trimmed.lastIndex(of: "}"),
           start <= end {
            return String(trimmed[start...end])
        }
        return trimmed
    }

    private func stringValue(_ any: Any?) -> String {
        switch any {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        default: return ""
        }
    }

    private func intValue(_ any: Any?) -> Int? {
        switch any {
        case let i as Int: return i
        case let n as NSNumber: return n.intValue
        case let s as String: return Int(s.trimmingCharacters(in: .whitespacesAndNewlines))
        default: return nil
        }
    }

    private func doubleValue(_ any: Any?) -> Double? {
        switch any {
        case let d as Double: return d
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s.trimmingCharacters(in: .whitespacesAndNewlines))
        default: return nil
        }
    }

    /// Queries the Gemini API for active `generateContent` models available to the provided API key.
    func fetchAvailableModels(apiKey: String) async throws -> [String] {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw VisionParserError.missingApiKey
        }
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models?key=\(trimmedKey)") else {
            throw VisionParserError.invalidResponse("Invalid models endpoint URL.")
        }

        let (data, response) = try await session.data(from: url)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw VisionParserError.invalidResponse("Non-HTTP response.")
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw VisionParserError.httpError(httpResponse.statusCode, bodyText)
        }

        struct ModelsListResponse: Decodable {
            struct ModelInfo: Decodable {
                let name: String
                let supportedGenerationMethods: [String]?
            }
            let models: [ModelInfo]?
        }

        let decoded = try JSONDecoder().decode(ModelsListResponse.self, from: data)
        let ids = (decoded.models ?? [])
            .filter { ($0.supportedGenerationMethods ?? []).contains("generateContent") }
            .map { $0.name.replacingOccurrences(of: "models/", with: "") }
            .filter { $0.contains("gemini") && !$0.contains("embedding") && !$0.contains("tts") && !$0.contains("image") }
        return Array(Set(ids)).sorted().reversed()
    }
}

enum ImagePreprocessor {
    static func preparedJPEGData(from image: UIImage, maxDimension: CGFloat, quality: CGFloat) -> Data? {
        let normalized = normalizedUpImage(image)
        let size = normalized.size
        guard size.width > 0, size.height > 0 else { return nil }

        let scale = min(1.0, maxDimension / max(size.width, size.height))
        let targetSize = CGSize(width: floor(size.width * scale), height: floor(size.height * scale))

        let renderer = UIGraphicsImageRenderer(size: targetSize)
        let resized = renderer.image { _ in
            normalized.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        return resized.jpegData(compressionQuality: quality)
    }

    static func normalizedUpImage(_ image: UIImage) -> UIImage {
        if image.imageOrientation == .up { return image }
        let renderer = UIGraphicsImageRenderer(size: image.size)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }

    /// Computes a generous normalized top-left crop rect around a detected QR code covering front ticket + peeking back ticket.
    static func previewBlockRect(aroundQRBox qrBox: CGRect) -> NormalizedCropRect {
        let qrW = max(0.03, qrBox.width)
        let qrH = max(0.03, qrBox.height)
        let rect = CGRect(
            x: max(0.0, qrBox.midX - 4.0 * qrW),
            y: max(0.0, qrBox.midY - 4.4 * qrH),
            width: 6.6 * qrW,
            height: 6.2 * qrH
        )
        return NormalizedCropRect(cgRect: rect)
    }

    static func croppedBlockImage(from image: UIImage, normRect: NormalizedCropRect) -> UIImage? {
        let up = normalizedUpImage(image)
        guard let cg = up.cgImage else { return nil }
        let imgW = CGFloat(cg.width)
        let imgH = CGFloat(cg.height)
        let pxRect = CGRect(
            x: floor(CGFloat(normRect.x) * imgW),
            y: floor(CGFloat(normRect.y) * imgH),
            width: ceil(CGFloat(normRect.width) * imgW),
            height: ceil(CGFloat(normRect.height) * imgH)
        ).intersection(CGRect(x: 0, y: 0, width: imgW, height: imgH))
        guard pxRect.width >= 8, pxRect.height >= 8, let cropped = cg.cropping(to: pxRect) else {
            return nil
        }
        return UIImage(cgImage: cropped, scale: up.scale, orientation: .up)
    }
}
