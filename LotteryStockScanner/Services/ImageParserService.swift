import Foundation
import UIKit

struct ImageParseOutcome {
    let candidates: [ParsedTicketCandidate]
    let parserUsed: String
    let drawDateDetected: String
    let rawDebugInfo: String
    let fallbackNote: String?
}

final class ImageParserService {
    private let geminiService = GeminiVisionService()
    private let backTicketVisionService = BackTicketVisionService()

    func parse(
        image: UIImage,
        settings: AppSettings,
        stockItems: [StockItem]
    ) async throws -> ImageParseOutcome {
        // Step 1: Detect all QR codes across the full-resolution image first (for exact `From` numbers)
        let qrBlocks = await TicketQRDetector.detectBlocks(in: image)
        let hasKey = !settings.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        if hasKey && settings.preferGeminiWhenKeyPresent {
            do {
                let result = try await geminiService.parseTicketImage(
                    image,
                    apiKey: settings.geminiApiKey,
                    model: settings.geminiModel,
                    stockItems: stockItems,
                    activeDateFilter: settings.activeDrawDateFilter,
                    qrBlocks: qrBlocks
                )
                let enrichedCandidates = attachPreviewCrops(to: result.candidates, using: qrBlocks)
                let label = qrBlocks.isEmpty
                    ? "Gemini Vision (\(settings.geminiModel))"
                    : "QR (\(qrBlocks.count) From) + Gemini Vision"
                return ImageParseOutcome(
                    candidates: enrichedCandidates,
                    parserUsed: label,
                    drawDateDetected: result.drawDateDetected,
                    rawDebugInfo: result.rawJSON,
                    fallbackNote: nil
                )
            } catch {
                let fallback = try await backTicketVisionService.parseTicketImage(
                    image,
                    stockItems: stockItems,
                    preDetectedQRBlocks: qrBlocks
                )
                let label = fallback.qrCount > 0
                    ? "QR (\(fallback.qrCount) From) + Apple Vision (Offline)"
                    : "Apple Vision OCR (Offline Fallback)"
                return ImageParseOutcome(
                    candidates: fallback.candidates,
                    parserUsed: label,
                    drawDateDetected: fallback.drawDate,
                    rawDebugInfo: "",
                    fallbackNote: "Gemini failed (\(error.localizedDescription)); used QR + Apple Vision."
                )
            }
        }

        let offline = try await backTicketVisionService.parseTicketImage(
            image,
            stockItems: stockItems,
            preDetectedQRBlocks: qrBlocks
        )
        let label = offline.qrCount > 0
            ? "QR (\(offline.qrCount) From) + Apple Vision"
            : "Apple Vision OCR (Offline)"
        return ImageParseOutcome(
            candidates: offline.candidates,
            parserUsed: label,
            drawDateDetected: offline.drawDate,
            rawDebugInfo: "",
            fallbackNote: offline.qrCount == 0 ? "No QR codes detected in photo; used full-image Apple Vision OCR." : nil
        )
    }

    private func attachPreviewCrops(
        to candidates: [ParsedTicketCandidate],
        using qrBlocks: [DetectedQRBlock]
    ) -> [ParsedTicketCandidate] {
        guard !qrBlocks.isEmpty else { return candidates }
        return candidates.map { cand in
            var copy = cand
            if copy.sourceBlockNormRect == nil,
               let match = qrBlocks.first(where: {
                   $0.payload.ticketNumber == copy.rawStartText
               }) ?? qrBlocks.first(where: {
                   if let g = $0.payload.groupCode {
                       return g.caseInsensitiveCompare(copy.groupCode) == .orderedSame
                   }
                   return false
               }) {
                copy.sourceBlockNormRect = ImagePreprocessor.previewBlockRect(aroundQRBox: match.normalizedBox)
            }
            return copy
        }
    }
}
