import Foundation
import UIKit
import Vision

/// Parsed fields extracted from a Nagaland lottery ticket QR payload.
struct TicketQRPayload: Hashable {
    let rawPayload: String
    let groupCode: String?
    let ticketNumber: String?
    let drawTime: DrawTime?
    let drawDate: String?
}

/// One physical ticket block anchored by a decoded QR code in a photo.
struct DetectedQRBlock: Identifiable {
    let id = UUID()
    let payload: TicketQRPayload
    /// Normalized bounding box in UIKit coordinates (origin top-left, 0..1).
    let normalizedBox: CGRect
}

enum TicketQRParser {
    static func parse(_ raw: String) -> TicketQRPayload {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let upper = trimmed.uppercased()

        // 1. Draw time (1PM / 6PM / 8PM)
        var drawTime: DrawTime? = nil
        if let timeMatch = firstCaptureGroups(for: #"\b(1|6|8)(?:[:.]00)?\s*P\.?M\.?\b"#, in: upper),
           let hour = timeMatch.first {
            switch hour {
            case "1": drawTime = .morning
            case "6": drawTime = .day
            case "8": drawTime = .evening
            default: break
            }
        }

        // 2. Draw date -> DD/MM/YYYY
        var drawDate: String? = nil
        let datePatterns = [
            #"\b(\d{2}[./-]\d{2}[./-]\d{4})\b"#,
            #"\b(\d{4}[./-]\d{2}[./-]\d{2})\b"#,
            #"\b(\d{2}[./-]\d{2}[./-]\d{2})\b"#,
            #"\b(\d{6})\b"#
        ]
        for pattern in datePatterns {
            if let token = firstMatch(for: pattern, in: upper),
               let formatted = parseAndFormatDate(token) {
                drawDate = formatted
                break
            }
        }

        // 3. Group + Ticket number (e.g. "69G 55550", "82G45105", "TKT NO: 86A 36390", or 6-digit bumper "A 961060")
        var groupCode: String? = nil
        var ticketNumber: String? = nil

        if let groups = firstCaptureGroups(for: #"\b(\d{2})\s*([A-Z]{1,2})\s*[-:/]?\s*(\d{5,6})\b"#, in: upper),
           groups.count >= 3 {
            groupCode = "\(groups[0])\(groups[1])"
            ticketNumber = groups[2]
        } else if let groups = firstCaptureGroups(for: #"\b([A-Z])\s*[-:/]?\s*(\d{6})\b"#, in: upper),
                  groups.count >= 2 {
            groupCode = groups[0]
            ticketNumber = groups[1]
        } else if let t5 = firstMatch(for: #"\b\d{5,6}\b"#, in: upper) {
            ticketNumber = t5
        }

        return TicketQRPayload(
            rawPayload: trimmed,
            groupCode: groupCode,
            ticketNumber: ticketNumber,
            drawTime: drawTime,
            drawDate: drawDate
        )
    }

    private static func parseAndFormatDate(_ raw: String) -> String? {
        let formats = [
            "dd/MM/yyyy", "dd.MM.yyyy", "dd-MM-yyyy",
            "yyyy-MM-dd", "yyyy/MM/dd", "yyyy.MM.dd",
            "dd/MM/yy", "dd.MM.yy", "dd-MM-yy",
            "ddMMyy"
        ]
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(secondsFromGMT: 0)

        let out = DateFormatter()
        out.locale = Locale(identifier: "en_US_POSIX")
        out.timeZone = TimeZone(secondsFromGMT: 0)
        out.dateFormat = "dd/MM/yyyy"

        for fmt in formats {
            parser.dateFormat = fmt
            if let date = parser.date(from: raw) {
                let year = Calendar(identifier: .gregorian).component(.year, from: date)
                if year >= 2020 && year <= 2035 {
                    return out.string(from: date)
                }
            }
        }
        return nil
    }

    private static func firstCaptureGroups(for pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        var groups: [String] = []
        for idx in 1..<match.numberOfRanges {
            if let swiftRange = Range(match.range(at: idx), in: text) {
                groups.append(String(text[swiftRange]))
            }
        }
        return groups
    }

    private static func firstMatch(for pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let swiftRange = Range(match.range, in: text) else { return nil }
        return String(text[swiftRange])
    }
}

/// Detects and decodes all QR codes in a photo across full-res frame and zoomed overlapping tiles.
enum TicketQRDetector {
    static func detectBlocks(in image: UIImage) async -> [DetectedQRBlock] {
        let upImage = ImagePreprocessor.normalizedUpImage(image)
        guard let cgImage = upImage.cgImage else { return [] }

        return await Task.detached(priority: .userInitiated) {
            var rawDetections: [DetectedQRBlock] = []

            // 1. Full image pass
            rawDetections.append(contentsOf: detectQR(in: cgImage, tileRect: CGRect(x: 0, y: 0, width: 1, height: 1)))

            // 2. Overlapping 2x2 tiles (and 3x3 on high-res camera photos) to catch small QR codes
            var tiles: [CGRect] = [
                CGRect(x: 0.0, y: 0.0, width: 0.56, height: 0.56),
                CGRect(x: 0.44, y: 0.0, width: 0.56, height: 0.56),
                CGRect(x: 0.0, y: 0.44, width: 0.56, height: 0.56),
                CGRect(x: 0.44, y: 0.44, width: 0.56, height: 0.56)
            ]

            if max(cgImage.width, cgImage.height) >= 1600 {
                let cols = 3
                let rows = 3
                for r in 0..<rows {
                    for c in 0..<cols {
                        let x = max(0.0, Double(c) * 0.31)
                        let y = max(0.0, Double(r) * 0.31)
                        let w = min(0.40, 1.0 - x)
                        let h = min(0.40, 1.0 - y)
                        tiles.append(CGRect(x: x, y: y, width: w, height: h))
                    }
                }
            }

            let imgW = CGFloat(cgImage.width)
            let imgH = CGFloat(cgImage.height)

            for tile in tiles {
                let pixelRect = CGRect(
                    x: floor(tile.origin.x * imgW),
                    y: floor(tile.origin.y * imgH),
                    width: ceil(tile.size.width * imgW),
                    height: ceil(tile.size.height * imgH)
                )
                guard let crop = cgImage.cropping(to: pixelRect) else { continue }
                rawDetections.append(contentsOf: detectQR(in: crop, tileRect: tile))
            }

            // Deduplicate & keep only QR payloads containing a valid ticket number
            var unique: [DetectedQRBlock] = []
            for det in rawDetections {
                guard det.payload.ticketNumber != nil else { continue }
                let isDup = unique.contains { existing in
                    let samePayload = existing.payload.rawPayload == det.payload.rawPayload
                    let closePos = hypot(
                        existing.normalizedBox.midX - det.normalizedBox.midX,
                        existing.normalizedBox.midY - det.normalizedBox.midY
                    ) < 0.09
                    return samePayload && closePos
                }
                if !isDup {
                    unique.append(det)
                }
            }

            // Sort top-to-bottom, left-to-right
            return unique.sorted { a, b in
                if abs(a.normalizedBox.midY - b.normalizedBox.midY) > 0.08 {
                    return a.normalizedBox.midY < b.normalizedBox.midY
                }
                return a.normalizedBox.midX < b.normalizedBox.midX
            }
        }.value
    }

    private static func detectQR(in cgImage: CGImage, tileRect: CGRect) -> [DetectedQRBlock] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }

        let results = request.results ?? []
        return results.compactMap { obs in
            guard let payloadStr = obs.payloadStringValue, !payloadStr.isEmpty else { return nil }
            let parsed = TicketQRParser.parse(payloadStr)
            // Vision boundingBox has origin bottom-left -> convert to UIKit top-left inside tile
            let localUIKit = CGRect(
                x: obs.boundingBox.origin.x,
                y: 1.0 - obs.boundingBox.maxY,
                width: obs.boundingBox.width,
                height: obs.boundingBox.height
            )
            let globalBox = CGRect(
                x: tileRect.origin.x + localUIKit.origin.x * tileRect.width,
                y: tileRect.origin.y + localUIKit.origin.y * tileRect.height,
                width: localUIKit.width * tileRect.width,
                height: localUIKit.height * tileRect.height
            )
            return DetectedQRBlock(payload: parsed, normalizedBox: globalBox)
        }
    }
}
