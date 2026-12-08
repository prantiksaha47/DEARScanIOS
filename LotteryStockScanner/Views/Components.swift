import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum AppTheme {
    static let accent = Color(red: 0.043, green: 0.443, blue: 0.467)
    static let accentDark = Color(red: 0.027, green: 0.278, blue: 0.329)
    static let softAccent = Color(red: 0.043, green: 0.443, blue: 0.467).opacity(0.12)
    static let gold = Color(red: 0.91, green: 0.56, blue: 0.08)

    static var heroGradient: LinearGradient {
        LinearGradient(
            colors: [
                Color(red: 0.035, green: 0.282, blue: 0.333),
                Color(red: 0.051, green: 0.467, blue: 0.478)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static var cardSurface: Color {
        Color(.secondarySystemGroupedBackground)
    }

    static var borderSubtle: Color {
        Color.primary.opacity(0.07)
    }

    static func color(for typeCode: String) -> Color {
        let upper = typeCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if upper.hasPrefix("M") { return Color(red: 0.88, green: 0.46, blue: 0.06) }
        if upper.hasPrefix("E") { return Color(red: 0.31, green: 0.34, blue: 0.82) }
        if upper.hasPrefix("D") { return accent }
        return Color.purple
    }

    static func icon(for drawTime: DrawTime) -> String {
        switch drawTime {
        case .morning: return "sun.max.fill"
        case .evening: return "moon.stars.fill"
        case .day: return "sunset.fill"
        case .other: return "sparkles"
        }
    }
}

struct AppCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 16
    var padding: CGFloat = 14
    var background: Color = AppTheme.cardSurface

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(AppTheme.borderSubtle, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.04), radius: 8, x: 0, y: 3)
    }
}

extension View {
    func appCard(cornerRadius: CGFloat = 16, padding: CGFloat = 14, background: Color = AppTheme.cardSurface) -> some View {
        modifier(AppCardModifier(cornerRadius: cornerRadius, padding: padding, background: background))
    }
}

struct TypeCodeBadge: View {
    let typeCode: String

    private var tint: Color {
        AppTheme.color(for: typeCode)
    }

    var body: some View {
        Text(typeCode)
            .font(.caption.weight(.bold).monospaced())
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(tint.opacity(0.14))
            .foregroundColor(tint)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(tint.opacity(0.25), lineWidth: 0.75)
            )
    }
}

struct StatPill: View {
    let title: String
    let value: String
    var onDarkBackground: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.5)
                .foregroundColor(onDarkBackground ? .white.opacity(0.72) : .secondary)
            Text(value)
                .font(.system(.subheadline, design: .rounded).weight(.bold).monospacedDigit())
                .foregroundColor(onDarkBackground ? .white : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(onDarkBackground ? Color.white.opacity(0.14) : Color(.tertiarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(onDarkBackground ? Color.white.opacity(0.18) : Color.primary.opacity(0.05), lineWidth: 1)
        )
    }
}

struct SettingIconBadge: View {
    let systemName: String
    let color: Color

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(.white)
            .frame(width: 28, height: 28)
            .background(color.gradient)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

struct StatusBadge: View {
    let status: EntryValidationStatus

    private var color: Color {
        switch status {
        case .verified: return Color(red: 0.11, green: 0.62, blue: 0.34)
        case .needsReview: return Color(red: 0.88, green: 0.50, blue: 0.06)
        case .overlapBlocked: return .red
        case .outOfStock: return .pink
        }
    }

    private var icon: String {
        switch status {
        case .verified: return "checkmark.shield.fill"
        case .needsReview: return "exclamationmark.triangle.fill"
        case .overlapBlocked: return "xmark.octagon.fill"
        case .outOfStock: return "questionmark.diamond.fill"
        }
    }

    var body: some View {
        Label(status.label, systemImage: icon)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(color.opacity(0.13))
            .foregroundColor(color)
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(color.opacity(0.22), lineWidth: 0.75)
            )
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct CameraImagePicker: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    let onCapture: (UIImage) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let parent: CameraImagePicker

        init(_ parent: CameraImagePicker) {
            self.parent = parent
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage {
                parent.onCapture(image)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

struct ShareableFile: Identifiable {
    let id = UUID()
    let url: URL
}

enum DrawDateSort {
    private static let formatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "dd/MM/yyyy"
        df.locale = Locale(identifier: "en_US_POSIX")
        return df
    }()

    static func sort(_ dates: [String]) -> [String] {
        dates.sorted { a, b in
            switch (formatter.date(from: a), formatter.date(from: b)) {
            case let (da?, db?):
                return da < db
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return a < b
            }
        }
    }
}

struct DrawDateChipsBar: View {
    let dates: [String]
    @Binding var selectedDate: String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chipButton(title: "All Days", icon: "calendar", value: "")
                ForEach(dates, id: \.self) { date in
                    chipButton(title: date, icon: nil, value: date)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func chipButton(title: String, icon: String?, value: String) -> some View {
        let isSelected = selectedDate == value
        return Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                selectedDate = value
            }
        } label: {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.caption2.weight(.semibold))
                }
                Text(title)
                    .font(.caption.weight(.semibold).monospacedDigit())
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background(
                Group {
                    if isSelected {
                        AppTheme.heroGradient
                    } else {
                        Color(.secondarySystemGroupedBackground)
                    }
                }
            )
            .foregroundColor(isSelected ? .white : .primary)
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(isSelected ? Color.clear : Color.primary.opacity(0.10), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

/// Native UIKit document picker using `asCopy: true` so CSV and PDF files from Files/WhatsApp/iCloud are cleanly selectable.
struct StockDocumentPicker: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    var contentTypes: [UTType] = [.item]
    let onPickURL: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: StockDocumentPicker

        init(_ parent: StockDocumentPicker) {
            self.parent = parent
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first {
                parent.onPickURL(url)
            }
            parent.dismiss()
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.dismiss()
        }
    }
}

typealias CSVDocumentPicker = StockDocumentPicker

/// Menu picker allowing Auto (CSV/Ticket) or manual selection of any M/E/D item code (5, 10, 30, 501, 502, 504).
struct TypeCodeMenuPicker: View {
    let resolvedTypeCode: String
    @Binding var manualTypeCode: String?
    let onSelect: (String?) -> Void

    private var tint: Color {
        manualTypeCode == nil ? AppTheme.color(for: resolvedTypeCode) : .orange
    }

    var body: some View {
        Menu {
            Button {
                manualTypeCode = nil
                onSelect(nil)
            } label: {
                Label("Auto (Stock / Ticket)", systemImage: manualTypeCode == nil ? "checkmark" : "sparkles")
            }

            Divider()

            ForEach(TypeMappingConfig.standardTypeGroups, id: \.title) { group in
                Menu(group.title) {
                    ForEach(group.codes, id: \.self) { code in
                        Button {
                            manualTypeCode = code
                            onSelect(code)
                        } label: {
                            if manualTypeCode == code {
                                Label(code, systemImage: "checkmark")
                            } else {
                                Text(code)
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(resolvedTypeCode)
                    .font(.subheadline.weight(.bold).monospaced())
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(tint.opacity(0.14))
            .foregroundColor(tint)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(tint.opacity(0.28), lineWidth: 0.75)
            )
        }
    }
}

struct SweepDayContext: Identifiable {
    let id = UUID()
    let day: String
}

/// Sheet for sweeping all remaining unallocated stock for one specific Draw Date into a chosen Code.
struct SweepRemainingStockSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let day: String
    @State private var selectedCodeId: UUID? = nil
    @State private var newCodeText: String = ""
    @State private var newStockistName: String = ""
    @State private var showCreateInline = false

    private var remaining: [RemainingStockRange] {
        store.remainingStockRanges(forDay: day)
    }

    private var totalQty: Int {
        remaining.reduce(0) { $0 + $1.totalTickets }
    }

    private var selectedCode: SellerCode? {
        guard let selectedCodeId else { return nil }
        return store.workspace.sellerCodes.first(where: { $0.id == selectedCodeId })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Day & Remaining Stock") {
                    HStack {
                        Text("Draw Date")
                        Spacer()
                        Text(day)
                            .font(.headline.monospacedDigit())
                    }
                    HStack {
                        Text("Remaining Ranges")
                        Spacer()
                        Text("\(remaining.count) ranges • \(totalQty) qty")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundColor(AppTheme.gold)
                    }
                }

                Section("Destination Stockist") {
                    if store.workspace.sellerCodes.isEmpty || showCreateInline {
                        TextField("New Stockist Code (e.g. MS)", text: $newCodeText)
                            .textInputAutocapitalization(.characters)
                        TextField("Stockist Name (e.g. MS MANJU SAHA)", text: $newStockistName)
                            .textInputAutocapitalization(.characters)
                        HStack {
                            Button("Create & Select") {
                                if let created = store.createCode(code: newCodeText, stockistName: newStockistName) {
                                    selectedCodeId = created.id
                                    showCreateInline = false
                                    newCodeText = ""
                                    newStockistName = ""
                                }
                            }
                            .disabled(newCodeText.trimmingCharacters(in: .whitespaces).isEmpty)

                            if !store.workspace.sellerCodes.isEmpty {
                                Spacer()
                                Button("Cancel") {
                                    showCreateInline = false
                                }
                                .foregroundColor(.secondary)
                            }
                        }
                    } else {
                        Picker("Target Stockist", selection: $selectedCodeId) {
                            ForEach(store.workspace.sellerCodes) { code in
                                Text("\(code.code) — \(code.displayTitle)").tag(Optional(code.id))
                            }
                        }
                        Button {
                            showCreateInline = true
                        } label: {
                            Label("Create New Stockist", systemImage: "plus.circle")
                        }
                    }
                }

                if !remaining.isEmpty {
                    Section("Preview (\(remaining.count) ranges)") {
                        ForEach(remaining) { rem in
                            HStack(spacing: 10) {
                                TypeCodeBadge(typeCode: rem.typeCode)
                                Text(rem.stockItem.groupCode)
                                    .font(.subheadline.weight(.semibold).monospaced())
                                Text("\(rem.fromFormatted)–\(rem.toFormatted)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(.secondary)
                                Spacer()
                                Text("\(rem.totalTickets)")
                                    .font(.subheadline.weight(.bold).monospacedDigit())
                            }
                        }
                    }
                }
            }
            .navigationTitle("Sweep Remaining")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sweep\(selectedCode.map { " → \($0.code)" } ?? "")") {
                        if let targetId = selectedCodeId {
                            let count = store.sweepRemainingStock(forDay: day, toCodeId: targetId)
                            if count > 0 {
                                dismiss()
                            }
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(selectedCodeId == nil || remaining.isEmpty)
                }
            }
            .onAppear {
                if selectedCodeId == nil {
                    selectedCodeId = store.workspace.sellerCodes.last?.id
                }
            }
        }
    }
}
