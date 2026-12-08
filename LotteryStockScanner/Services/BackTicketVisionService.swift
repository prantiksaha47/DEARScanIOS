import CoreImage
import Foundation
import UIKit
import Vision

/// On-device parser:
/// 1. Uses `TicketQRDetector` to read each block's exact `From` number (and Group/Date/Time) from its QR code.
/// 2. Crops the peeking back-ticket strip above each QR code, enhances it with CoreImage (3.0x Lanczos upscale + high-contrast grayscale),
///    and runs Apple Vision (`VNRecognizeTextRequest` `.accurate`, `en-US`) + colon/subsequence + 3-letter digit-word matching to read the `To` number.
/// 3. Falls back to full-image + 2x2 tile Apple Vision OCR if no QR codes were detected.
final class BackTicketVisionService {
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    struct RecognizedObservation {
        let text: String
        /// Normalized box in UIKit coordinates (origin top-left, y increases downward 0..1).
        let box: CGRect
        let confidence: Double
    }

    struct TicketRead {
        let groupCode: String
        let numberText: String
        let numberValue: Int
        let spelledWords: String
        let box: CGRect
        let confidence: Double
        let confirmedByWords: Bool
    }

    func parseTicketImage(
        _ image: UIImage,
        stockItems: [StockItem],
        preDetectedQRBlocks: [DetectedQRBlock]? = nil
    ) async throws -> (candidates: [ParsedTicketCandidate], drawDate: String, qrCount: Int) {
        let upImage = ImagePreprocessor.normalizedUpImage(image)
        let qrBlocks: [DetectedQRBlock]
        if let preDetectedQRBlocks {
            qrBlocks = preDetectedQRBlocks
        } else {
            qrBlocks = await TicketQRDetector.detectBlocks(in: upImage)
        }

        let knownGroups = Set(stockItems.map { $0.groupCode.uppercased() })

        if !qrBlocks.isEmpty {
            let result = try await parseUsingQRBlocks(
                upImage: upImage,
                qrBlocks: qrBlocks,
                knownGroups: knownGroups,
                stockItems: stockItems
            )
            return (result.candidates, result.drawDate, qrBlocks.count)
        }

        let fallback = try await parseFullImageFallback(
            upImage: upImage,
            knownGroups: knownGroups,
            stockItems: stockItems
        )
        return (fallback.candidates, fallback.drawDate, 0)
    }

    // MARK: - QR-Anchored Back-Ticket Reading

    private func parseUsingQRBlocks(
        upImage: UIImage,
        qrBlocks: [DetectedQRBlock],
        knownGroups: Set<String>,
        stockItems: [StockItem]
    ) async throws -> (candidates: [ParsedTicketCandidate], drawDate: String) {
        guard let cg = upImage.cgImage else {
            throw VisionParserError.invalidImage
        }

        return try await Task.detached(priority: .userInitiated) {
            let imgW = CGFloat(cg.width)
            let imgH = CGFloat(cg.height)
            var candidates: [ParsedTicketCandidate] = []
            var globalDetectedDate = qrBlocks.compactMap { $0.payload.drawDate }.first ?? ""

            for block in qrBlocks {
                let qrBox = block.normalizedBox
                let qrW = max(0.03, qrBox.width)
                let qrH = max(0.03, qrBox.height)

                // Full ticket block around this QR (for header date/time + front strip verification)
                let fullBlockNorm = CGRect(
                    x: max(0.0, qrBox.midX - 3.6 * qrW),
                    y: max(0.0, qrBox.midY - 3.9 * qrH),
                    width: 6.0 * qrW,
                    height: 5.3 * qrH
                ).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))

                // Upper strip isolating ONLY the peeking back ticket above the front ticket's own top strip
                // (Front ticket's own top number strip sits ~1.2..1.55*qrH above qrBox.midY;
                //  peeking back ticket sits ~1.9..2.95*qrH above qrBox.midY; neighbor stack above sits >=3.4*qrH).
                let backStripNorm = CGRect(
                    x: max(0.0, qrBox.midX - 3.5 * qrW),
                    y: max(0.0, qrBox.midY - 3.35 * qrH),
                    width: 5.8 * qrW,
                    height: 1.75 * qrH
                ).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))

                let fullBlockObs = self.recognizeCrop(cg: cg, normRect: fullBlockNorm, imgW: imgW, imgH: imgH, enhance: false)
                let backPlainObs = self.recognizeCrop(cg: cg, normRect: backStripNorm, imgW: imgW, imgH: imgH, enhance: false)
                let backEnhancedObs = self.recognizeCrop(cg: cg, normRect: backStripNorm, imgW: imgW, imgH: imgH, enhance: true)

                let allHeaderObs = fullBlockObs + backPlainObs + backEnhancedObs
                let peekingBackObs = (backEnhancedObs + backPlainObs).filter { obs in
                    let relY = (qrBox.midY - obs.box.midY) / qrH
                    return relY >= 1.78 && relY <= 3.15
                }
                let ocrDate = self.extractDrawDate(from: allHeaderObs)
                let blockDate = block.payload.drawDate ?? ocrDate
                if globalDetectedDate.isEmpty && !blockDate.isEmpty {
                    globalDetectedDate = blockDate
                }

                let rawFromText = block.payload.ticketNumber ?? ""
                let fromValue = Int(rawFromText) ?? 0
                let expectedDigitsCount = max(5, rawFromText.count)
                let groupFromQR = block.payload.groupCode.map { self.normalizeGroupCode($0, knownGroups: knownGroups) }

                let frontAndHeaderReads = self.extractTicketReads(
                    from: allHeaderObs,
                    knownGroups: knownGroups,
                    fallbackGroup: groupFromQR,
                    expectedDigitWidth: expectedDigitsCount
                )
                let peekingReads = self.extractTicketReads(
                    from: peekingBackObs,
                    knownGroups: knownGroups,
                    fallbackGroup: groupFromQR,
                    expectedDigitWidth: expectedDigitsCount
                )

                let resolvedGroup = groupFromQR
                    ?? frontAndHeaderReads.first(where: { !$0.groupCode.isEmpty })?.groupCode
                    ?? ""

                let timeAnchors = self.extractDrawTimeAnchors(from: allHeaderObs)
                let resolvedTime = block.payload.drawTime
                    ?? timeAnchors.first?.time
                    ?? self.inferDrawTime(near: CGPoint(x: qrBox.midX, y: qrBox.midY), groupCode: resolvedGroup, timeAnchors: timeAnchors, stockItems: stockItems)

                let matchingStock = self.findContainingStockForFrom(
                    groupCode: resolvedGroup,
                    drawTime: resolvedTime,
                    drawDate: blockDate,
                    fromValue: fromValue,
                    stockItems: stockItems
                )

                let canHaveBackTicket = matchingStock.map { fromValue < $0.toNumber } ?? true

                // Strategy A: Direct / word-verified back-ticket OCR read strictly inside peeking back-ticket band
                let directBackRead: TicketRead? = canHaveBackTicket
                    ? self.selectBackTicketRead(
                        from: peekingReads,
                        fromValue: fromValue,
                        groupCode: resolvedGroup,
                        qrBox: qrBox,
                        matchingStock: matchingStock,
                        stockItems: stockItems,
                        drawTime: resolvedTime,
                        drawDate: blockDate
                    )
                    : nil

                // Strategy B: Noisy-OCR subsequence matcher restricted strictly to peeking back-ticket band
                let noisyBackMatch: (value: Int, confidence: Double)? = canHaveBackTicket
                    ? Self.findBestBackTicketFromNoisyObservations(
                        observations: peekingBackObs,
                        fromValue: fromValue,
                        numberWidth: expectedDigitsCount,
                        groupCode: resolvedGroup,
                        knownGroups: knownGroups,
                        matchingStock: matchingStock,
                        qrBox: qrBox
                    )
                    : nil

                let chosenEndText: String
                let chosenSpelledWords: String
                let confidence: Double
                let note: String

                if let direct = directBackRead,
                   (direct.confirmedByWords || matchingStock?.contains(start: fromValue, end: direct.numberValue) == true || noisyBackMatch == nil) {
                    chosenEndText = direct.numberText
                    chosenSpelledWords = direct.spelledWords
                    confidence = min(0.99, max(0.88, direct.confidence))
                    note = "From via QR + Back ticket via Apple Vision"
                } else if let noisy = noisyBackMatch {
                    chosenEndText = TicketNumberFormatter.format(noisy.value, width: expectedDigitsCount)
                    chosenSpelledWords = ""
                    confidence = noisy.confidence
                    note = "From via QR + Back ticket via Stock-Verified Vision"
                } else {
                    chosenEndText = rawFromText
                    chosenSpelledWords = ""
                    confidence = 0.92
                    note = "Single ticket (From = To via QR)"
                }

                candidates.append(
                    ParsedTicketCandidate(
                        id: UUID(),
                        groupCode: resolvedGroup,
                        drawTime: resolvedTime,
                        drawDate: blockDate,
                        rawStartText: rawFromText,
                        rawEndText: chosenEndText,
                        spelledWordsStart: "QR: \(rawFromText)",
                        spelledWordsEnd: chosenSpelledWords,
                        confidence: confidence,
                        notes: note,
                        fromVerifiedByQR: true,
                        sourceBlockNormRect: ImagePreprocessor.previewBlockRect(aroundQRBox: qrBox)
                    )
                )
            }

            return (candidates, globalDetectedDate)
        }.value
    }

    private func findContainingStockForFrom(
        groupCode: String,
        drawTime: DrawTime,
        drawDate: String,
        fromValue: Int,
        stockItems: [StockItem]
    ) -> StockItem? {
        let candidates = stockItems.filter { stock in
            stock.groupCode.caseInsensitiveCompare(groupCode) == .orderedSame &&
            stock.drawTime == drawTime &&
            stock.contains(start: fromValue, end: fromValue)
        }
        if !drawDate.isEmpty, let dateMatch = candidates.first(where: { $0.drawDate == drawDate }) {
            return dateMatch
        }
        return candidates.first
    }

    /// Matches noisy Vision OCR strings (where vertical 3-letter words inject extra digits between real digits)
    /// against valid numbers in `(fromValue + 1)...upperBound`.
    static func findBestBackTicketFromNoisyObservations(
        observations: [RecognizedObservation],
        fromValue: Int,
        numberWidth: Int,
        groupCode: String,
        knownGroups: Set<String>,
        matchingStock: StockItem?,
        qrBox: CGRect
    ) -> (value: Int, confidence: Double)? {
        guard fromValue > 0 else { return nil }

        let fromStr = TicketNumberFormatter.format(fromValue, width: numberWidth)
        let upperBound = matchingStock.map { min($0.toNumber, fromValue + 250) } ?? (fromValue + 200)
        guard fromValue + 1 <= upperBound else { return nil }

        let seriesCount = matchingStock?.seriesCount ?? 0

        // Extract candidate digit-bearing tokens from observations in the back strip
        var tokensToScore: [(digits: [Character], raw: String, lastChar: Character?, obs: RecognizedObservation)] = []
        for obs in observations {
            let upper = obs.text.uppercased()
            // Skip boilerplate / date lines
            if upper.contains("NAGALAND") || upper.contains("STATE") || upper.contains("LOTTER") ||
                upper.contains("CRORE") || upper.contains("DEAR") || upper.contains("2025") ||
                upper.contains("2026") || upper.contains("2027") {
                continue
            }

            // Skip observations that clearly belong to a DIFFERENT known group (e.g. neighboring stack leaking in)
            if let explicitGroup = extractLeadingGroupIfClean(from: upper, knownGroups: knownGroups),
               !groupCode.isEmpty,
               explicitGroup.caseInsensitiveCompare(groupCode) != .orderedSame {
                continue
            }

            // Use the portion after the last letter (separating the Group prefix like "6:9:G" or "9E7PA" from the ticket number)
            let numberSegment: String
            if let lastSpace = upper.lastIndex(of: " ") {
                let tail = String(upper[upper.index(after: lastSpace)...])
                let tailDigits = tail.filter { $0.isNumber }
                numberSegment = tailDigits.count >= numberWidth ? tail : upper
            } else {
                numberSegment = upper
            }

            let digits = Array(numberSegment.filter { $0.isNumber })
            guard digits.count >= numberWidth, digits.count <= numberWidth + 6 else { continue }

            // Ignore if digits exactly match the front QR number
            if String(digits) == fromStr { continue }

            tokensToScore.append((digits, upper, digits.last, obs))
        }

        guard !tokensToScore.isEmpty else { return nil }

        var bestMatch: (value: Int, score: Double)?
        for item in tokensToScore {
            let extraDigits = item.digits.count - numberWidth
            let isAboveQR = item.obs.box.midY < qrBox.minY

            // Score how well this token matches `fromValue` itself; if it cleanly represents the front ticket,
            // reject it so a single-piece front ticket never hallucinates a bogus `To` number.
            let fromChars = Array(fromStr)
            let fromSelfScore: Double?
            if let fromSpan = orderedSubsequenceSpan(needle: fromChars, haystack: item.digits) {
                var s = 100.0
                s -= Double(abs(fromSpan - numberWidth)) * 4.0
                s -= Double(max(0, extraDigits)) * 1.5
                s += Double(numberWidth) * 5.0
                if isAboveQR { s += 8.0 }
                if item.lastChar == fromChars.last { s += 6.0 }
                else if item.digits.dropLast().last == fromChars.last { s += 3.0 }
                fromSelfScore = s
            } else {
                fromSelfScore = nil
            }

            var bestItemCand: (value: Int, score: Double)?
            for cand in (fromValue + 1)...upperBound {
                let candStr = TicketNumberFormatter.format(cand, width: numberWidth)
                let candChars = Array(candStr)
                guard let span = orderedSubsequenceSpan(needle: candChars, haystack: item.digits) else { continue }

                let commonPrefix = zip(fromStr, candStr).prefix(while: { $0 == $1 }).count
                var score = 100.0
                score -= Double(abs(span - numberWidth)) * 4.0
                score -= Double(max(0, extraDigits)) * 1.5
                score += Double(commonPrefix) * 5.0
                if isAboveQR { score += 8.0 }
                if item.lastChar == candChars.last { score += 6.0 }
                else if item.digits.dropLast().last == candChars.last { score += 3.0 }

                // Series alignment hints (soft bonus, not hard filter)
                if seriesCount == 5 && cand % 5 == 0 {
                    score += 12.0
                } else if seriesCount == 10 && (cand % 10 == 8 || cand % 10 == 9) {
                    score += 12.0
                }

                if bestItemCand == nil || score > bestItemCand!.score {
                    bestItemCand = (cand, score)
                }
            }

            if let bestItemCand {
                if let fromSelfScore, fromSelfScore >= bestItemCand.score - 8.0 {
                    continue
                }
                if bestMatch == nil || bestItemCand.score > bestMatch!.score {
                    bestMatch = bestItemCand
                }
            }
        }

        guard let bestMatch, bestMatch.score >= 85.0 else { return nil }
        return (bestMatch.value, bestMatch.score >= 105.0 ? 0.94 : 0.86)
    }

    private static func orderedSubsequenceSpan(needle: [Character], haystack: [Character]) -> Int? {
        var i = 0
        var firstIdx = -1
        var lastIdx = -1
        for (j, ch) in haystack.enumerated() {
            if i < needle.count && ch == needle[i] {
                if firstIdx == -1 { firstIdx = j }
                lastIdx = j
                i += 1
            }
        }
        guard i == needle.count else { return nil }
        return lastIdx - firstIdx + 1
    }

    private static func extractLeadingGroupIfClean(from upper: String, knownGroups: Set<String>) -> String? {
        let pattern = #"^\s*([0-9]{2})\s*[:.\s]?\s*([A-Z])\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(upper.startIndex..., in: upper)
        guard let match = regex.firstMatch(in: upper, range: range),
              let dRange = Range(match.range(at: 1), in: upper),
              let lRange = Range(match.range(at: 2), in: upper) else { return nil }
        let cand = "\(upper[dRange])\(upper[lRange])"
        return knownGroups.contains(cand) ? cand : nil
    }

    private func recognizeCrop(
        cg: CGImage,
        normRect: CGRect,
        imgW: CGFloat,
        imgH: CGFloat,
        enhance: Bool
    ) -> [RecognizedObservation] {
        let pixelRect = CGRect(
            x: floor(normRect.origin.x * imgW),
            y: floor(normRect.origin.y * imgH),
            width: ceil(normRect.size.width * imgW),
            height: ceil(normRect.size.height * imgH)
        )
        guard pixelRect.width >= 20, pixelRect.height >= 20,
              let croppedCG = cg.cropping(to: pixelRect) else {
            return []
        }

        let targetCG: CGImage
        if enhance, let boosted = enhanceCropForOCR(croppedCG) {
            targetCG = boosted
        } else {
            targetCG = croppedCG
        }

        let boxes = performAppleVisionOCR(cgImage: targetCG)
        return boxes.map { obs in
            let globalBox = CGRect(
                x: normRect.origin.x + obs.box.origin.x * normRect.width,
                y: normRect.origin.y + obs.box.origin.y * normRect.height,
                width: obs.box.width * normRect.width,
                height: obs.box.height * normRect.height
            )
            return RecognizedObservation(text: obs.text, box: globalBox, confidence: obs.confidence)
        }
    }

    /// 3.0x Lanczos upscale + high-contrast grayscale for tiny/shadowed back-ticket digits and 3-letter words.
    private func enhanceCropForOCR(_ cgImage: CGImage) -> CGImage? {
        var ciImage = CIImage(cgImage: cgImage)

        if let lanczos = CIFilter(name: "CILanczosScaleTransform") {
            lanczos.setValue(ciImage, forKey: kCIInputImageKey)
            lanczos.setValue(3.0, forKey: kCIInputScaleKey)
            lanczos.setValue(1.0, forKey: kCIInputAspectRatioKey)
            if let out = lanczos.outputImage {
                ciImage = out
            }
        }

        if let color = CIFilter(name: "CIColorControls") {
            color.setValue(ciImage, forKey: kCIInputImageKey)
            color.setValue(1.35, forKey: kCIInputContrastKey)
            color.setValue(0.0, forKey: kCIInputSaturationKey)
            if let out = color.outputImage {
                ciImage = out
            }
        }

        return ciContext.createCGImage(ciImage, from: ciImage.extent)
    }

    private func performAppleVisionOCR(cgImage: CGImage) -> [RecognizedObservation] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.008

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }

        let results = request.results ?? []
        return results.compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            let uikitBox = CGRect(
                x: obs.boundingBox.origin.x,
                y: 1.0 - obs.boundingBox.maxY,
                width: obs.boundingBox.width,
                height: obs.boundingBox.height
            )
            return RecognizedObservation(
                text: top.string,
                box: uikitBox,
                confidence: Double(top.confidence)
            )
        }
    }

    // MARK: - Full-Image Fallback (When No QR Codes Detected)

    private func parseFullImageFallback(
        upImage: UIImage,
        knownGroups: Set<String>,
        stockItems: [StockItem]
    ) async throws -> (candidates: [ParsedTicketCandidate], drawDate: String) {
        guard let cg = upImage.cgImage else {
            throw VisionParserError.invalidImage
        }

        return await Task.detached(priority: .userInitiated) {
            var observations = self.performAppleVisionOCR(cgImage: cg)

            if cg.width >= 600 && cg.height >= 600 {
                let imgW = CGFloat(cg.width)
                let imgH = CGFloat(cg.height)
                let tiles: [CGRect] = [
                    CGRect(x: 0.0, y: 0.0, width: 0.56, height: 0.56),
                    CGRect(x: 0.44, y: 0.0, width: 0.56, height: 0.56),
                    CGRect(x: 0.0, y: 0.44, width: 0.56, height: 0.56),
                    CGRect(x: 0.44, y: 0.44, width: 0.56, height: 0.56)
                ]
                for tile in tiles {
                    observations.append(contentsOf: self.recognizeCrop(cg: cg, normRect: tile, imgW: imgW, imgH: imgH, enhance: false))
                }
            }

            let detectedDate = self.extractDrawDate(from: observations)
            let timeAnchors = self.extractDrawTimeAnchors(from: observations)
            let ticketReads = self.extractTicketReads(
                from: observations,
                knownGroups: knownGroups,
                fallbackGroup: nil,
                expectedDigitWidth: nil
            )

            let candidates = self.clusterIntoStacks(
                reads: ticketReads,
                timeAnchors: timeAnchors,
                detectedDate: detectedDate,
                stockItems: stockItems
            )
            return (candidates, detectedDate)
        }.value
    }

    // MARK: - Ticket Number & Digit-Word Extraction

    private func extractDrawDate(from observations: [RecognizedObservation]) -> String {
        let pattern = #"\b(\d{2})[-./](\d{2})[-./](20\d{2})\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return "" }

        for obs in observations {
            let range = NSRange(obs.text.startIndex..., in: obs.text)
            if let match = regex.firstMatch(in: obs.text, range: range),
               let dRange = Range(match.range(at: 1), in: obs.text),
               let mRange = Range(match.range(at: 2), in: obs.text),
               let yRange = Range(match.range(at: 3), in: obs.text) {
                return "\(obs.text[dRange])/\(obs.text[mRange])/\(obs.text[yRange])"
            }
        }
        return ""
    }

    private func extractDrawTimeAnchors(from observations: [RecognizedObservation]) -> [(time: DrawTime, box: CGRect)] {
        var anchors: [(DrawTime, CGRect)] = []
        for obs in observations {
            let upper = obs.text.uppercased().replacingOccurrences(of: " ", with: "")
            if upper.contains("1.00P") || upper.contains("1:00P") || upper.contains("1.00PM") || upper.contains("100PM") {
                anchors.append((.morning, obs.box))
            } else if upper.contains("8.00P") || upper.contains("8:00P") || upper.contains("8.00PM") || upper.contains("800PM") {
                anchors.append((.evening, obs.box))
            } else if upper.contains("6.00P") || upper.contains("6:00P") || upper.contains("6.00PM") || upper.contains("600PM") {
                anchors.append((.day, obs.box))
            }
        }
        return anchors
    }

    private func extractTicketReads(
        from observations: [RecognizedObservation],
        knownGroups: Set<String>,
        fallbackGroup: String?,
        expectedDigitWidth: Int?
    ) -> [TicketRead] {
        let groupAndNumberPattern = #"([0-9A-Z][:.\s]?[0-9A-Z][:.\s]?[A-Z])\s*[:.\-\s]*([0-9IlOoSsBbZz:\s]{5,12})"#
        let standalonePattern = #"\b([0-9IlOoSsBbZz:\s]{5,11})\b"#
        guard let groupRegex = try? NSRegularExpression(pattern: groupAndNumberPattern),
              let standaloneRegex = try? NSRegularExpression(pattern: standalonePattern) else {
            return []
        }

        var reads: [TicketRead] = []
        for obs in observations {
            let upper = obs.text.uppercased()
            let nsRange = NSRange(upper.startIndex..., in: upper)
            let matches = groupRegex.matches(in: upper, range: nsRange)

            if !matches.isEmpty {
                for match in matches {
                    guard let gRange = Range(match.range(at: 1), in: upper),
                          let nRange = Range(match.range(at: 2), in: upper) else { continue }

                    let rawGroup = String(upper[gRange]).filter { $0.isLetter || $0.isNumber }
                    let group = normalizeGroupCode(rawGroup, knownGroups: knownGroups)
                    var cleanedDigits = normalizeDigits(String(upper[nRange]))

                    guard cleanedDigits.count >= 5, cleanedDigits.count <= 6,
                          Int(cleanedDigits) != nil else { continue }

                    let spelled = decodeNearbySpelledWords(around: obs.box, in: observations)
                    var confirmed = false
                    if let wordDigits = spelled.digits, wordDigits.count == cleanedDigits.count {
                        cleanedDigits = wordDigits
                        confirmed = true
                    }

                    guard let numberValue = Int(cleanedDigits) else { continue }
                    reads.append(
                        TicketRead(
                            groupCode: group,
                            numberText: cleanedDigits,
                            numberValue: numberValue,
                            spelledWords: spelled.wordsString,
                            box: obs.box,
                            confidence: obs.confidence,
                            confirmedByWords: confirmed
                        )
                    )
                }
            } else if let fallbackGroup, !fallbackGroup.isEmpty {
                let sMatches = standaloneRegex.matches(in: upper, range: nsRange)
                for match in sMatches {
                    guard let nRange = Range(match.range(at: 1), in: upper) else { continue }
                    var cleanedDigits = normalizeDigits(String(upper[nRange]))
                    let targetLen = expectedDigitWidth ?? 5
                    guard cleanedDigits.count == targetLen,
                          !upper.contains("2026"), !upper.contains("2025"), !upper.contains("2027"),
                          Int(cleanedDigits) != nil else { continue }

                    let spelled = decodeNearbySpelledWords(around: obs.box, in: observations)
                    var confirmed = false
                    if let wordDigits = spelled.digits, wordDigits.count == cleanedDigits.count {
                        cleanedDigits = wordDigits
                        confirmed = true
                    }

                    guard let numberValue = Int(cleanedDigits) else { continue }
                    reads.append(
                        TicketRead(
                            groupCode: fallbackGroup,
                            numberText: cleanedDigits,
                            numberValue: numberValue,
                            spelledWords: spelled.wordsString,
                            box: obs.box,
                            confidence: obs.confidence * 0.95,
                            confirmedByWords: confirmed
                        )
                    )
                }
            }
        }
        return deduplicateSpatialReads(reads)
    }

    private func decodeNearbySpelledWords(
        around box: CGRect,
        in observations: [RecognizedObservation]
    ) -> (digits: String?, wordsString: String) {
        let wordMap: [String: Character] = [
            "ZRO": "0", "ZERO": "0",
            "ONE": "1",
            "TWO": "2",
            "TRE": "3", "THR": "3", "THREE": "3",
            "FOR": "4", "FOUR": "4",
            "FVE": "5", "FIV": "5", "FIVE": "5",
            "SIX": "6",
            "SVN": "7", "SEV": "7", "SEVEN": "7",
            "EGT": "8", "EIG": "8", "EIGHT": "8",
            "NIN": "9", "NINE": "9"
        ]

        let nearby = observations.filter { obs in
            abs(obs.box.midX - box.midX) < 0.22 &&
            abs(obs.box.midY - box.midY) < 0.055
        }

        var matchedWords: [String] = []
        var digits = ""
        for obs in nearby.sorted(by: { $0.box.minX < $1.box.minX }) {
            let tokens = obs.text.uppercased().split { !$0.isLetter }.map(String.init)
            for token in tokens {
                if let digit = wordMap[token] {
                    matchedWords.append(token)
                    digits.append(digit)
                }
            }
        }
        return (digits.count >= 5 ? digits : nil, matchedWords.joined(separator: " "))
    }

    private func selectBackTicketRead(
        from reads: [TicketRead],
        fromValue: Int,
        groupCode: String,
        qrBox: CGRect,
        matchingStock: StockItem?,
        stockItems: [StockItem],
        drawTime: DrawTime,
        drawDate: String
    ) -> TicketRead? {
        let qrH = max(0.03, qrBox.height)
        let distinctReads = reads.filter { read in
            guard read.numberValue > fromValue else { return false }
            let diff = read.numberValue - fromValue
            guard diff <= 250 else { return false }
            let relY = (qrBox.midY - read.box.midY) / qrH
            guard relY >= 1.78 && relY <= 3.15 else { return false }
            if !groupCode.isEmpty && !read.groupCode.isEmpty &&
                read.groupCode.caseInsensitiveCompare(groupCode) != .orderedSame {
                return false
            }
            if let matchingStock, !read.confirmedByWords, read.numberValue > matchingStock.toNumber {
                return false
            }
            return true
        }
        guard !distinctReads.isEmpty else { return nil }

        let scored = distinctReads.map { read -> (read: TicketRead, score: Double) in
            var score = read.confidence * 10.0
            if !groupCode.isEmpty && read.groupCode.caseInsensitiveCompare(groupCode) == .orderedSame {
                score += 20.0
            }
            if read.box.midY < qrBox.minY {
                score += 15.0
            }
            if read.confirmedByWords {
                score += 20.0
            }
            let diff = read.numberValue - fromValue
            if diff > 0 && diff <= 1000 {
                score += 25.0
            } else if diff > 1000 {
                score -= 15.0
            }
            if stockItems.contains(where: { stock in
                stock.groupCode.caseInsensitiveCompare(groupCode) == .orderedSame &&
                stock.drawTime == drawTime &&
                (drawDate.isEmpty || stock.drawDate == drawDate) &&
                stock.contains(start: min(fromValue, read.numberValue), end: max(fromValue, read.numberValue))
            }) {
                score += 35.0
            }
            return (read, score)
        }

        return scored.max(by: { $0.score < $1.score })?.read
    }

    private func deduplicateSpatialReads(_ reads: [TicketRead]) -> [TicketRead] {
        var kept: [TicketRead] = []
        for read in reads.sorted(by: { ($0.confirmedByWords ? 1 : 0, $0.confidence) > ($1.confirmedByWords ? 1 : 0, $1.confidence) }) {
            let duplicate = kept.contains { existing in
                existing.groupCode == read.groupCode &&
                existing.numberValue == read.numberValue &&
                abs(existing.box.midX - read.box.midX) < 0.08 &&
                abs(existing.box.midY - read.box.midY) < 0.04
            }
            if !duplicate {
                kept.append(read)
            }
        }
        return kept
    }

    private func normalizeGroupCode(_ raw: String, knownGroups: Set<String>) -> String {
        if knownGroups.isEmpty || knownGroups.contains(raw) {
            return raw
        }
        let chars = Array(raw)
        guard chars.count == 3 else { return raw }
        let c0 = ocrCharToDigit(chars[0])
        let c1 = ocrCharToDigit(chars[1])
        let fixed = String([c0, c1, chars[2]])
        if knownGroups.contains(fixed) { return fixed }
        return raw
    }

    private func ocrCharToDigit(_ ch: Character) -> Character {
        switch ch {
        case "O", "Q", "D": return "0"
        case "I", "L": return "1"
        case "Z": return "2"
        case "S": return "5"
        case "B": return "8"
        default: return ch
        }
    }

    private func normalizeDigits(_ raw: String) -> String {
        var out = ""
        for ch in raw {
            if ch.isNumber {
                out.append(ch)
            } else if ch == "O" || ch == "Q" {
                out.append("0")
            } else if ch == "I" || ch == "L" {
                out.append("1")
            } else if ch == "S" {
                out.append("5")
            } else if ch == "B" {
                out.append("8")
            }
        }
        return out
    }

    private func clusterIntoStacks(
        reads: [TicketRead],
        timeAnchors: [(time: DrawTime, box: CGRect)],
        detectedDate: String,
        stockItems: [StockItem]
    ) -> [ParsedTicketCandidate] {
        let byGroup = Dictionary(grouping: reads) { $0.groupCode }
        var candidates: [ParsedTicketCandidate] = []

        for (group, groupReads) in byGroup {
            let sorted = groupReads.sorted { $0.box.midY < $1.box.midY }
            var uniqueClusters: [[TicketRead]] = []

            for read in sorted {
                if let idx = uniqueClusters.firstIndex(where: { cluster in
                    guard let first = cluster.first else { return false }
                    let sameXCol = abs(first.box.midX - read.box.midX) < 0.30
                    let closeY = abs(first.box.midY - read.box.midY) < 0.22
                    return sameXCol && closeY
                }) {
                    uniqueClusters[idx].append(read)
                } else {
                    uniqueClusters.append([read])
                }
            }

            for cluster in uniqueClusters {
                let distinctByValue = Dictionary(grouping: cluster) { $0.numberValue }
                    .values
                    .compactMap { $0.max(by: { $0.confidence < $1.confidence }) }
                    .sorted { $0.numberValue < $1.numberValue }

                guard let first = distinctByValue.first else { continue }
                let last = distinctByValue.last ?? first

                let avgCenter = CGPoint(
                    x: cluster.map { $0.box.midX }.reduce(0, +) / CGFloat(cluster.count),
                    y: cluster.map { $0.box.midY }.reduce(0, +) / CGFloat(cluster.count)
                )
                let drawTime = inferDrawTime(near: avgCenter, groupCode: group, timeAnchors: timeAnchors, stockItems: stockItems)
                let avgConf = cluster.map { $0.confidence }.reduce(0, +) / Double(cluster.count)

                let unionBox = cluster.reduce(first.box) { $0.union($1.box) }
                let paddedBox = CGRect(
                    x: max(0.0, unionBox.origin.x - 0.14),
                    y: max(0.0, unionBox.origin.y - 0.10),
                    width: min(1.0, unionBox.width + 0.34),
                    height: min(1.0, unionBox.height + 0.24)
                )

                candidates.append(
                    ParsedTicketCandidate(
                        id: UUID(),
                        groupCode: group,
                        drawTime: drawTime,
                        drawDate: detectedDate,
                        rawStartText: first.numberText,
                        rawEndText: last.numberText,
                        spelledWordsStart: first.spelledWords,
                        spelledWordsEnd: last.spelledWords,
                        confidence: avgConf,
                        notes: "Apple Vision OCR",
                        sourceBlockNormRect: NormalizedCropRect(cgRect: paddedBox)
                    )
                )
            }
        }

        return candidates.sorted {
            if $0.drawTime.sortOrder != $1.drawTime.sortOrder {
                return $0.drawTime.sortOrder < $1.drawTime.sortOrder
            }
            return $0.groupCode < $1.groupCode
        }
    }

    private func inferDrawTime(
        near point: CGPoint,
        groupCode: String,
        timeAnchors: [(time: DrawTime, box: CGRect)],
        stockItems: [StockItem]
    ) -> DrawTime {
        let stockTimes = Set(stockItems.filter { $0.groupCode.caseInsensitiveCompare(groupCode) == .orderedSame }.map { $0.drawTime })
        if stockTimes.count == 1, let onlyTime = stockTimes.first {
            return onlyTime
        }

        let nearest = timeAnchors.min { a, b in
            let da = hypot(a.box.midX - point.x, a.box.midY - point.y)
            let db = hypot(b.box.midX - point.x, b.box.midY - point.y)
            return da < db
        }
        if let nearest, hypot(nearest.box.midX - point.x, nearest.box.midY - point.y) < 0.35 {
            return nearest.time
        }

        return stockTimes.first ?? .morning
    }
}
