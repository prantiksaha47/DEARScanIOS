import SwiftUI

enum ReviewEditField: Hashable {
    case group(UUID)
    case drawDate(UUID)
    case start(UUID)
    case end(UUID)

    var candidateId: UUID {
        switch self {
        case .group(let id), .drawDate(let id), .start(let id), .end(let id):
            return id
        }
    }
}

struct ScanReviewSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let targetCodeId: UUID
    let image: UIImage
    let photoId: UUID
    let photoFilename: String
    let parserUsed: String
    let drawDateDetected: String
    let fallbackNote: String?

    @State private var items: [ValidatedCandidate]
    @State private var showZoomedImage = false
    @State private var previewCandidateId: UUID? = nil
    @FocusState private var focusedField: ReviewEditField?

    init(
        targetCodeId: UUID,
        image: UIImage,
        photoId: UUID,
        photoFilename: String,
        parserUsed: String,
        drawDateDetected: String,
        fallbackNote: String?,
        initialItems: [ValidatedCandidate]
    ) {
        self.targetCodeId = targetCodeId
        self.image = image
        self.photoId = photoId
        self.photoFilename = photoFilename
        self.parserUsed = parserUsed
        self.drawDateDetected = drawDateDetected
        self.fallbackNote = fallbackNote
        _items = State(initialValue: initialItems)
    }

    private var targetCodeName: String {
        store.workspace.sellerCodes.first(where: { $0.id == targetCodeId })?.displayTitle ?? "Selected Code"
    }

    private var includedItems: [ValidatedCandidate] {
        items.filter { $0.candidate.isIncluded }
    }

    private var hasBlockingError: Bool {
        includedItems.contains { item in
            if item.entry.status == .overlapBlocked { return true }
            if store.workspace.settings.blockOutOfStockEntries && item.entry.status == .outOfStock { return true }
            return false
        }
    }

    private var activePreviewCandidate: ValidatedCandidate? {
        let activeId = focusedField?.candidateId ?? previewCandidateId
        guard let activeId else { return nil }
        return items.first(where: { $0.id == activeId })
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let previewItem = activePreviewCandidate {
                    FloatingTicketBlockCard(
                        image: image,
                        cropRect: previewItem.candidate.sourceBlockNormRect,
                        groupCode: previewItem.candidate.groupCode,
                        typeCode: previewItem.entry.typeCode,
                        rawStart: previewItem.candidate.rawStartText,
                        rawEnd: previewItem.candidate.rawEndText,
                        totalQty: previewItem.entry.totalQty,
                        onExpandFullPhoto: { showZoomedImage = true },
                        onDismiss: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                focusedField = nil
                                previewCandidateId = nil
                            }
                        }
                    )
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .padding(.bottom, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                List {
                    Section {
                        Button {
                            showZoomedImage = true
                        } label: {
                            HStack(spacing: 14) {
                                ZStack(alignment: .bottomTrailing) {
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 76, height: 98)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                                        )

                                    Image(systemName: "magnifyingglass.circle.fill")
                                        .font(.title3)
                                        .foregroundStyle(.white, AppTheme.accent)
                                        .padding(4)
                                }

                                VStack(alignment: .leading, spacing: 5) {
                                    Text("TARGET: \(targetCodeName)")
                                        .font(.caption.weight(.bold))
                                        .foregroundColor(.secondary)
                                    Text(parserUsed)
                                        .font(.subheadline.weight(.bold))
                                        .foregroundColor(AppTheme.accent)
                                    if !drawDateDetected.isEmpty {
                                        Label(drawDateDetected, systemImage: "calendar")
                                            .font(.caption.weight(.semibold).monospacedDigit())
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(AppTheme.softAccent)
                                            .foregroundColor(AppTheme.accent)
                                            .clipShape(Capsule())
                                    }
                                    Text("Tap any number field to float its ticket crop")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 2)
                        }
                        .buttonStyle(.plain)

                        if let fallbackNote, !fallbackNote.isEmpty {
                            Label(fallbackNote, systemImage: "info.circle.fill")
                                .font(.caption)
                                .foregroundColor(AppTheme.gold)
                        }
                    }

                    Section {
                        if items.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("No ticket stacks detected.")
                                    .font(.headline)
                                Text("Add a stack manually below or verify your Gemini API key in Settings for dense multi-stack photos.")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            .padding(.vertical, 6)
                        } else {
                            ForEach($items) { $item in
                                let isPreviewing = activePreviewCandidate?.id == item.id
                                CandidateReviewRow(
                                    item: $item,
                                    isPreviewing: isPreviewing,
                                    focusedField: $focusedField,
                                    onTogglePreview: {
                                        withAnimation(.easeInOut(duration: 0.2)) {
                                            if previewCandidateId == item.id && focusedField?.candidateId != item.id {
                                                previewCandidateId = nil
                                            } else {
                                                previewCandidateId = item.id
                                            }
                                        }
                                    },
                                    onChange: {
                                        revalidateAll()
                                    }
                                )
                            }
                            .onDelete { offsets in
                                items.remove(atOffsets: offsets)
                                revalidateAll()
                            }
                        }

                        Button {
                            addBlankCandidate()
                        } label: {
                            Label("Add Missing Ticket Stack", systemImage: "plus.circle.fill")
                        }
                    } header: {
                        HStack {
                            Text("Parsed Stacks (\(includedItems.count) selected)")
                            Spacer()
                            Text("Total Qty: \(includedItems.reduce(0) { $0 + $1.entry.totalQty })")
                                .font(.caption.weight(.semibold))
                        }
                    }
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Review Scan")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: focusedField) { newFocus in
                if let candidateId = newFocus?.candidateId {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        previewCandidateId = candidateId
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save (\(includedItems.count))") {
                        let record = ScannedPhotoRecord(
                            id: photoId,
                            filename: photoFilename,
                            parsedAt: Date(),
                            parserUsed: parserUsed,
                            drawDateDetected: drawDateDetected,
                            itemCount: includedItems.count
                        )
                        if store.commitValidatedCandidates(items, toCodeId: targetCodeId, photoRecord: record) {
                            dismiss()
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(includedItems.isEmpty || hasBlockingError)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    if let active = activePreviewCandidate {
                        Text("\(active.candidate.groupCode.isEmpty ? "—" : active.candidate.groupCode) • \(active.entry.fromFormatted)–\(active.entry.toFormatted) (\(active.entry.totalQty) qty)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button("Done") {
                        focusedField = nil
                    }
                    .fontWeight(.semibold)
                }
            }
            .sheet(isPresented: $showZoomedImage) {
                ZoomablePhotoView(image: image)
            }
        }
    }

    private func revalidateAll() {
        let updated = store.revalidateBatch(candidates: items.map { $0.candidate }, sourcePhotoId: photoId)
        items = updated
    }

    private func addBlankCandidate() {
        let candidate = ParsedTicketCandidate(
            id: UUID(),
            groupCode: store.workspace.stockItems.first?.groupCode ?? "69G",
            drawTime: .morning,
            drawDate: drawDateDetected,
            rawStartText: "",
            rawEndText: "",
            spelledWordsStart: "",
            spelledWordsEnd: "",
            confidence: 1.0,
            notes: "Manual entry"
        )
        items.append(
            ValidationEngine.validate(
                candidate: candidate,
                stockItems: store.workspace.stockItems,
                existingCodes: store.workspace.sellerCodes,
                settings: store.workspace.settings,
                sourcePhotoId: photoId
            )
        )
        revalidateAll()
    }
}

/// Pinned floating cropped ticket block preview card shown above the editor while inspecting/editing a stack.
struct FloatingTicketBlockCard: View {
    let image: UIImage
    let cropRect: NormalizedCropRect?
    let groupCode: String
    let typeCode: String
    let rawStart: String
    let rawEnd: String
    let totalQty: Int
    let onExpandFullPhoto: () -> Void
    let onDismiss: () -> Void

    @State private var showFullImage = false
    @State private var zoomed = false
    @State private var cachedCrop: UIImage? = nil

    private var cacheKey: String {
        if let cropRect {
            return "\(cropRect.x)-\(cropRect.y)-\(cropRect.width)-\(cropRect.height)"
        }
        return "full"
    }

    private var displayImage: UIImage {
        if showFullImage || cropRect == nil {
            return image
        }
        return cachedCrop ?? image
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                TypeCodeBadge(typeCode: typeCode)

                VStack(alignment: .leading, spacing: 1) {
                    Text(groupCode.isEmpty ? "Editing Ticket Block" : "\(groupCode) • Ticket Block")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.primary)
                    Text("\(rawStart.isEmpty ? "?" : rawStart) → \(rawEnd.isEmpty ? "?" : rawEnd) • \(totalQty) qty")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundColor(.secondary)
                }

                Spacer()

                if cropRect != nil {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            showFullImage.toggle()
                        }
                    } label: {
                        Text(showFullImage ? "Block Crop" : "Full Photo")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(AppTheme.softAccent)
                            .foregroundColor(AppTheme.accent)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        zoomed.toggle()
                    }
                } label: {
                    Image(systemName: zoomed ? "minus.magnifyingglass" : "plus.magnifyingglass")
                        .font(.caption.weight(.bold))
                        .padding(6)
                        .background(Color(.tertiarySystemGroupedBackground))
                        .foregroundColor(.primary)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)

                Button(action: onExpandFullPhoto) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.caption.weight(.bold))
                        .padding(6)
                        .background(Color(.tertiarySystemGroupedBackground))
                        .foregroundColor(.primary)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .padding(6)
                        .background(Color.secondary.opacity(0.16))
                        .foregroundColor(.secondary)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
            }

            GeometryReader { geo in
                ScrollView([.horizontal, .vertical], showsIndicators: zoomed) {
                    Image(uiImage: displayImage)
                        .resizable()
                        .scaledToFit()
                        .frame(
                            width: zoomed ? geo.size.width * 1.9 : geo.size.width,
                            height: zoomed ? geo.size.height * 1.9 : geo.size.height
                        )
                        .onTapGesture(count: 2) {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                zoomed.toggle()
                            }
                        }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .frame(height: 150)
            .background(Color(white: 0.08))
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(Color.primary.opacity(0.12), lineWidth: 1)
            )
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(AppTheme.accent.opacity(0.45), lineWidth: 1.5)
        )
        .shadow(color: Color.black.opacity(0.18), radius: 14, x: 0, y: 6)
        .task(id: cacheKey) {
            if let cropRect {
                cachedCrop = ImagePreprocessor.croppedBlockImage(from: image, normRect: cropRect)
            } else {
                cachedCrop = nil
            }
        }
    }
}

private struct CandidateReviewRow: View {
    @Binding var item: ValidatedCandidate
    let isPreviewing: Bool
    var focusedField: FocusState<ReviewEditField?>.Binding
    let onTogglePreview: () -> Void
    let onChange: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Toggle("", isOn: Binding(
                    get: { item.candidate.isIncluded },
                    set: { newVal in
                        item.candidate.isIncluded = newVal
                        onChange()
                    }
                ))
                .labelsHidden()

                TypeCodeMenuPicker(
                    resolvedTypeCode: item.entry.typeCode,
                    manualTypeCode: Binding(
                        get: { item.candidate.manualTypeCode },
                        set: { item.candidate.manualTypeCode = $0 }
                    )
                ) { selected in
                    if let selected,
                       let parsed = TypeMappingConfig.default.parseTypeCode(selected) {
                        item.candidate.drawTime = parsed.drawTime
                    }
                    onChange()
                }

                if item.candidate.fromVerifiedByQR {
                    Label("QR From", systemImage: "qrcode")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.teal.opacity(0.15))
                        .foregroundColor(.teal)
                        .clipShape(Capsule())
                }

                Button(action: onTogglePreview) {
                    Image(systemName: isPreviewing ? "viewfinder.circle.fill" : "viewfinder.circle")
                        .font(.body)
                        .foregroundColor(isPreviewing ? AppTheme.accent : .secondary)
                }
                .buttonStyle(.plain)

                Spacer()

                StatusBadge(status: item.entry.status)
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Group")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    TextField("69G", text: Binding(
                        get: { item.candidate.groupCode },
                        set: { newVal in
                            item.candidate.groupCode = newVal.uppercased()
                            onChange()
                        }
                    ))
                    .focused(focusedField, equals: .group(item.id))
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.characters)
                    .frame(width: 72)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Time")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Picker("Time", selection: Binding(
                        get: { item.candidate.drawTime },
                        set: { newVal in
                            item.candidate.drawTime = newVal
                            if let manual = item.candidate.manualTypeCode, manual.count > 1 {
                                item.candidate.manualTypeCode = "\(newVal.rawValue)\(manual.dropFirst())"
                            }
                            onChange()
                        }
                    )) {
                        ForEach(DrawTime.allCases) { time in
                            Text(time.rawValue).tag(time)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 120)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Draw Date")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    TextField("DD/MM/YYYY", text: Binding(
                        get: { item.candidate.drawDate },
                        set: { newVal in
                            item.candidate.drawDate = newVal
                            onChange()
                        }
                    ))
                    .focused(focusedField, equals: .drawDate(item.id))
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                }
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Photo Start")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    TextField("55550", text: Binding(
                        get: { item.candidate.rawStartText },
                        set: { newVal in
                            item.candidate.rawStartText = newVal.filter { $0.isNumber }
                            onChange()
                        }
                    ))
                    .focused(focusedField, equals: .start(item.id))
                    .keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospacedDigit())
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Photo End")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    TextField("55565", text: Binding(
                        get: { item.candidate.rawEndText },
                        set: { newVal in
                            item.candidate.rawEndText = newVal.filter { $0.isNumber }
                            onChange()
                        }
                    ))
                    .focused(focusedField, equals: .end(item.id))
                    .keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospacedDigit())
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("+4/+1 Rule")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Toggle(isOn: Binding(
                        get: { item.candidate.applyEndDigitRule },
                        set: { newVal in
                            item.candidate.applyEndDigitRule = newVal
                            onChange()
                        }
                    )) {
                        EmptyView()
                    }
                    .labelsHidden()
                }
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Actual Range: \(item.entry.fromFormatted) – \(item.entry.toFormatted)")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                    Text("\(item.entry.uniqueCount) nos × \(item.entry.seriesCount) series = \(item.entry.totalQty) qty")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                if item.entry.endOffsetApplied > 0 {
                    Text("+\(item.entry.endOffsetApplied) applied")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.blue.opacity(0.14))
                        .foregroundColor(.blue)
                        .clipShape(Capsule())
                }
            }
            .padding(10)
            .background(Color(.tertiarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            if !item.entry.spelledWords.isEmpty {
                Text("Words read: \(item.entry.spelledWords)")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            Text(item.entry.statusMessage)
                .font(.caption)
                .foregroundColor(item.entry.status == .overlapBlocked || item.entry.status == .outOfStock ? .red : .secondary)
        }
        .padding(.vertical, 6)
        .listRowBackground(
            isPreviewing
                ? AppTheme.accent.opacity(0.06)
                : Color(.secondarySystemGroupedBackground)
        )
        .opacity(item.candidate.isIncluded ? 1.0 : 0.55)
    }
}

struct ZoomablePhotoView: View {
    @Environment(\.dismiss) private var dismiss
    let image: UIImage
    @State private var scale: CGFloat = 1.0

    var body: some View {
        NavigationStack {
            ScrollView([.horizontal, .vertical]) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: UIScreen.main.bounds.width * scale)
                    .onTapGesture(count: 2) {
                        withAnimation {
                            scale = scale > 1.2 ? 1.0 : 2.2
                        }
                    }
            }
            .navigationTitle("Photo Inspection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(scale > 1.2 ? "1x" : "2.2x") {
                        withAnimation {
                            scale = scale > 1.2 ? 1.0 : 2.2
                        }
                    }
                }
            }
        }
    }
}
