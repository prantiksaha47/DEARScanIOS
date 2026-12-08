import PhotosUI
import SwiftUI

struct PendingScanPayload: Identifiable {
    let id = UUID()
    let image: UIImage
    let photoId: UUID
    let photoFilename: String
    let outcome: ImageParseOutcome
    let validated: [ValidatedCandidate]
}

struct CodeDetailView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let codeId: UUID

    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showCamera = false
    @State private var scanQueue: [PendingScanPayload] = []
    @State private var activeScanPayload: PendingScanPayload? = nil
    @State private var editingEntry: TicketEntry? = nil
    @State private var showAddManual = false
    @State private var showEditCodeSheet = false
    @State private var showSweepConfirm = false
    @State private var inspectedPhoto: UIImage? = nil

    private var code: SellerCode? {
        store.workspace.sellerCodes.first(where: { $0.id == codeId })
    }

    private var activeDayFilter: String {
        PurchaseCSVParser.normalizeDate(store.workspace.settings.activeDrawDateFilter)
    }

    private var filteredEntries: [TicketEntry] {
        guard let code else { return [] }
        return store.filteredEntries(for: code, drawDateFilter: activeDayFilter)
    }

    private var filteredPhotos: [ScannedPhotoRecord] {
        guard let code else { return [] }
        if activeDayFilter.isEmpty { return code.photos }
        return code.photos.filter {
            let d = PurchaseCSVParser.normalizeDate($0.drawDateDetected)
            return d.isEmpty || d == activeDayFilter
        }
    }

    private var activeDayRemaining: [RemainingStockRange] {
        guard !activeDayFilter.isEmpty else { return [] }
        return store.remainingStockRanges(forDay: activeDayFilter)
    }

    private var groupedEntriesByDayAndType: [(header: String, totalQty: Int, entries: [TicketEntry])] {
        let sorted = filteredEntries
        if activeDayFilter.isEmpty {
            // Group by Draw Date first when viewing All Days, then sort by Type inside each day
            let byDate = Dictionary(grouping: sorted) { $0.drawDate.isEmpty ? "No Date" : $0.drawDate }
            let dates = DrawDateSort.sort(Array(byDate.keys))
            return dates.map { date in
                let dayEntries = XLSXExporter.sortedEntries(byDate[date] ?? [])
                let qty = dayEntries.reduce(0) { $0 + $1.totalQty }
                return (date, qty, dayEntries)
            }
        } else {
            let sortedByType = XLSXExporter.sortedEntries(sorted)
            var groups: [(String, Int, [TicketEntry])] = []
            for entry in sortedByType {
                if let lastIdx = groups.indices.last, groups[lastIdx].0 == entry.typeCode {
                    groups[lastIdx].2.append(entry)
                    groups[lastIdx].1 += entry.totalQty
                } else {
                    groups.append((entry.typeCode, entry.totalQty, [entry]))
                }
            }
            return groups
        }
    }

    var body: some View {
        Group {
            if let code {
                List {
                    Section {
                        // Hero Code Card
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("WORKSHEET • \(code.code)")
                                        .font(.system(size: 11, weight: .bold))
                                        .tracking(0.8)
                                        .foregroundColor(.white.opacity(0.75))
                                    Text(code.displayTitle)
                                        .font(.system(.headline, design: .rounded).weight(.bold))
                                        .foregroundColor(.white)
                                }
                                Spacer()
                                let isCodeDone = code.isDone(forDay: activeDayFilter)
                                Button {
                                    store.toggleCodeDone(code.id, forDay: activeDayFilter)
                                } label: {
                                    Label(isCodeDone ? "Done" : "In Progress", systemImage: isCodeDone ? "checkmark.circle.fill" : "clock")
                                        .font(.caption.weight(.bold))
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 6)
                                        .background(isCodeDone ? Color.green : Color.white.opacity(0.18))
                                        .foregroundColor(.white)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }

                            HStack(spacing: 8) {
                                StatPill(title: "Lines", value: "\(filteredEntries.count)", onDarkBackground: true)
                                StatPill(title: "Unique Nos.", value: "\(filteredEntries.reduce(0) { $0 + $1.uniqueCount })", onDarkBackground: true)
                                StatPill(title: "Total Qty", value: "\(filteredEntries.reduce(0) { $0 + $1.totalQty })", onDarkBackground: true)
                            }
                        }
                        .padding(15)
                        .background(AppTheme.heroGradient)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .shadow(color: AppTheme.accent.opacity(0.22), radius: 10, x: 0, y: 5)

                        if !store.availableDrawDates.isEmpty {
                            DrawDateChipsBar(
                                dates: store.availableDrawDates,
                                selectedDate: Binding(
                                    get: { store.workspace.settings.activeDrawDateFilter },
                                    set: { newVal in
                                        store.workspace.settings.activeDrawDateFilter = newVal
                                        store.save()
                                    }
                                )
                            )
                            .padding(.top, 2)
                        }

                        // Scan & Import Actions
                        VStack(spacing: 8) {
                            HStack(spacing: 8) {
                                Button {
                                    showCamera = true
                                } label: {
                                    VStack(spacing: 4) {
                                        Image(systemName: "camera.fill")
                                            .font(.headline)
                                        Text("Camera")
                                            .font(.caption.weight(.semibold))
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(AppTheme.accent)
                                    .foregroundColor(.white)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)

                                PhotosPicker(
                                    selection: $selectedPhotoItems,
                                    maxSelectionCount: 10,
                                    matching: .images
                                ) {
                                    VStack(spacing: 4) {
                                        Image(systemName: "photo.on.rectangle.angled")
                                            .font(.headline)
                                        Text("Photos")
                                            .font(.caption.weight(.semibold))
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(AppTheme.softAccent)
                                    .foregroundColor(AppTheme.accent)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }

                                Button {
                                    showAddManual = true
                                } label: {
                                    VStack(spacing: 4) {
                                        Image(systemName: "keyboard")
                                            .font(.headline)
                                        Text("Manual")
                                            .font(.caption.weight(.semibold))
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(Color(.secondarySystemGroupedBackground))
                                    .foregroundColor(.primary)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .stroke(AppTheme.borderSubtle, lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                            }

                            if !activeDayRemaining.isEmpty {
                                let remQty = activeDayRemaining.reduce(0) { $0 + $1.totalTickets }
                                Button {
                                    showSweepConfirm = true
                                } label: {
                                    Label("Sweep Remaining (\(activeDayFilter): \(activeDayRemaining.count) ranges • \(remQty) qty)", systemImage: "arrow.down.doc.fill")
                                        .font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .background(AppTheme.gold.opacity(0.16))
                                        .foregroundColor(AppTheme.gold)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .stroke(AppTheme.gold.opacity(0.30), lineWidth: 1)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                    if !filteredPhotos.isEmpty {
                        Section {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 10) {
                                    ForEach(filteredPhotos) { photo in
                                        if let uiImage = store.photoImage(for: photo.filename) {
                                            Button {
                                                inspectedPhoto = uiImage
                                            } label: {
                                                ZStack(alignment: .bottom) {
                                                    Image(uiImage: uiImage)
                                                        .resizable()
                                                        .scaledToFill()
                                                        .frame(width: 72, height: 92)
                                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                                                    Text("\(photo.itemCount) stacks")
                                                        .font(.system(size: 10, weight: .bold))
                                                        .foregroundColor(.white)
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 3)
                                                        .frame(maxWidth: .infinity)
                                                        .background(Color.black.opacity(0.55))
                                                        .clipShape(
                                                            UnevenRoundedRectangle(
                                                                topLeadingRadius: 0,
                                                                bottomLeadingRadius: 12,
                                                                bottomTrailingRadius: 12,
                                                                topTrailingRadius: 0
                                                            )
                                                        )
                                                }
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                        .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                                                )
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        } header: {
                            Text("Scanned Photos (\(filteredPhotos.count))")
                                .font(.caption.weight(.bold))
                                .textCase(nil)
                        }
                    }

                    if groupedEntriesByDayAndType.isEmpty {
                        Section {
                            VStack(spacing: 10) {
                                Image(systemName: "doc.text.viewfinder")
                                    .font(.system(size: 34))
                                    .foregroundStyle(AppTheme.heroGradient)
                                Text(activeDayFilter.isEmpty ? "No ticket ranges yet for \(code.code)" : "No ticket ranges on \(activeDayFilter) for \(code.code)")
                                    .font(.headline)
                                    .multilineTextAlignment(.center)
                                Text("Scan a photo, pick from Photos, or add a range manually.")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 20)
                        }
                    } else {
                        ForEach(groupedEntriesByDayAndType, id: \.header) { group in
                            Section {
                                ForEach(group.entries) { entry in
                                    Button {
                                        editingEntry = entry
                                    } label: {
                                        HStack(spacing: 10) {
                                            VStack(alignment: .leading, spacing: 4) {
                                                HStack(spacing: 8) {
                                                    if activeDayFilter.isEmpty {
                                                        TypeCodeBadge(typeCode: entry.typeCode)
                                                    }
                                                    Text(entry.groupCode)
                                                        .font(.subheadline.weight(.bold).monospaced())
                                                    Text("\(entry.fromFormatted) – \(entry.toFormatted)")
                                                        .font(.body.weight(.semibold).monospacedDigit())
                                                }
                                                .foregroundColor(.primary)

                                                HStack(spacing: 8) {
                                                    Text("\(entry.uniqueCount) nos × \(entry.seriesCount) series")
                                                        .font(.caption)
                                                        .foregroundColor(.secondary)
                                                    if entry.endOffsetApplied > 0 {
                                                        Text("+\(entry.endOffsetApplied) rule")
                                                            .font(.caption2.weight(.bold))
                                                            .padding(.horizontal, 6)
                                                            .padding(.vertical, 2)
                                                            .background(Color.blue.opacity(0.12))
                                                            .foregroundColor(.blue)
                                                            .clipShape(Capsule())
                                                    }
                                                }
                                            }
                                            Spacer()
                                            VStack(alignment: .trailing, spacing: 4) {
                                                Text("\(entry.totalQty)")
                                                    .font(.system(.headline, design: .rounded).weight(.bold).monospacedDigit())
                                                    .foregroundColor(.primary)
                                                StatusBadge(status: entry.status)
                                            }
                                        }
                                        .padding(.vertical, 3)
                                    }
                                    .swipeActions(edge: .trailing) {
                                        Button(role: .destructive) {
                                            store.deleteEntry(entry.id, fromCode: code.id)
                                        } label: {
                                            Label("Delete", systemImage: "trash")
                                        }
                                    }
                                }
                            } header: {
                                HStack {
                                    Text(group.header)
                                        .font(.subheadline.weight(.bold))
                                        .foregroundColor(.primary)
                                    Spacer()
                                    Text("\(group.entries.count) lines • \(group.totalQty) qty")
                                        .font(.caption.weight(.medium).monospacedDigit())
                                }
                                .textCase(nil)
                            }
                        }
                    }

                    if let nextCode = nextIncompleteCode(after: code.id) {
                        Section {
                            Button {
                                if !code.isDone(forDay: activeDayFilter) {
                                    store.toggleCodeDone(code.id, forDay: activeDayFilter)
                                }
                                store.workspace.selectedCodeId = nextCode.id
                                store.save()
                                dismiss()
                            } label: {
                                Label("Mark Done & Switch to \(nextCode.code)", systemImage: "arrow.right.circle.fill")
                                    .frame(maxWidth: .infinity)
                                    .font(.headline)
                            }
                            .tint(.green)
                        }
                    }
                }
                .navigationTitle(code.code)
                .navigationBarTitleDisplayMode(.inline)
                .alert("Sweep Remaining Stock?", isPresented: $showSweepConfirm) {
                    Button("Cancel", role: .cancel) {}
                    Button("Sweep to \(code.code)") {
                        store.sweepRemainingStock(forDay: activeDayFilter, toCodeId: code.id)
                    }
                } message: {
                    let remQty = activeDayRemaining.reduce(0) { $0 + $1.totalTickets }
                    Text("This will move all \(activeDayRemaining.count) remaining unallocated stock ranges (\(remQty) qty) for \(activeDayFilter) into \(code.code).")
                }
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Edit Stockist") {
                            showEditCodeSheet = true
                        }
                    }
                }
            } else {
                Text("Stockist not found")
                    .foregroundColor(.secondary)
            }
        }
        .onAppear {
            store.workspace.selectedCodeId = codeId
        }
        .onChange(of: selectedPhotoItems) { newItems in
            guard !newItems.isEmpty else { return }
            Task {
                await processPickedPhotos(newItems)
                selectedPhotoItems = []
            }
        }
        .sheet(isPresented: $showCamera) {
            CameraImagePicker { captured in
                Task { await processSingleImage(captured) }
            }
        }
        .sheet(item: $activeScanPayload, onDismiss: {
            advanceScanQueue()
        }) { payload in
            ScanReviewSheet(
                targetCodeId: codeId,
                image: payload.image,
                photoId: payload.photoId,
                photoFilename: payload.photoFilename,
                parserUsed: payload.outcome.parserUsed,
                drawDateDetected: payload.outcome.drawDateDetected,
                fallbackNote: payload.outcome.fallbackNote,
                initialItems: payload.validated
            )
        }
        .sheet(item: $editingEntry) { entry in
            ManualEntrySheet(codeId: codeId, existingEntry: entry)
        }
        .sheet(isPresented: $showAddManual) {
            ManualEntrySheet(codeId: codeId, existingEntry: nil)
        }
        .sheet(isPresented: $showEditCodeSheet) {
            if let code {
                EditCodeSheet(code: code)
            }
        }
        .sheet(item: Binding(
            get: { inspectedPhoto.map { IdentifiableImage(image: $0) } },
            set: { inspectedPhoto = $0?.image }
        )) { wrapper in
            ZoomablePhotoView(image: wrapper.image)
        }
    }

    private func nextIncompleteCode(after currentId: UUID) -> SellerCode? {
        store.workspace.sellerCodes.first(where: { $0.id != currentId && !$0.isDone(forDay: activeDayFilter) })
    }

    private func processSingleImage(_ image: UIImage) async {
        if let result = await store.parseImage(image) {
            let payload = PendingScanPayload(
                image: image,
                photoId: result.photoId,
                photoFilename: result.filename,
                outcome: result.outcome,
                validated: result.validated
            )
            if activeScanPayload == nil {
                activeScanPayload = payload
            } else {
                scanQueue.append(payload)
            }
        }
    }

    private func processPickedPhotos(_ items: [PhotosPickerItem]) async {
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self),
               let img = UIImage(data: data) {
                await processSingleImage(img)
            }
        }
    }

    private func advanceScanQueue() {
        guard activeScanPayload == nil, !scanQueue.isEmpty else { return }
        activeScanPayload = scanQueue.removeFirst()
    }
}

private struct IdentifiableImage: Identifiable {
    let id = UUID()
    let image: UIImage
}

struct ManualEntrySheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let codeId: UUID
    let existingEntry: TicketEntry?

    private enum EditField: Hashable {
        case group, date, start, end
    }

    @State private var groupCode: String = ""
    @State private var drawTime: DrawTime = .morning
    @State private var drawDate: String = ""
    @State private var rawStartText: String = ""
    @State private var rawEndText: String = ""
    @State private var manualTypeCode: String? = nil
    @State private var applyEndRule: Bool = true
    @State private var preview: ValidatedCandidate? = nil
    @State private var showPhotoBanner = false
    @State private var showFullZoom = false
    @FocusState private var focusedField: EditField?

    private var linkedPhotoImage: UIImage? {
        guard let photoId = existingEntry?.sourcePhotoId,
              let code = store.workspace.sellerCodes.first(where: { $0.id == codeId }),
              let record = code.photos.first(where: { $0.id == photoId }) else {
            return nil
        }
        return store.photoImage(for: record.filename)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if showPhotoBanner, let linkedPhotoImage {
                    FloatingTicketBlockCard(
                        image: linkedPhotoImage,
                        cropRect: existingEntry?.sourceBlockNormRect,
                        groupCode: groupCode,
                        typeCode: preview?.entry.typeCode ?? (manualTypeCode ?? "\(drawTime.rawValue)5"),
                        rawStart: rawStartText,
                        rawEnd: rawEndText.isEmpty ? rawStartText : rawEndText,
                        totalQty: preview?.entry.totalQty ?? 0,
                        onExpandFullPhoto: { showFullZoom = true },
                        onDismiss: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                focusedField = nil
                                showPhotoBanner = false
                            }
                        }
                    )
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .padding(.bottom, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                Form {
                    Section("Ticket Details") {
                        TextField("Group (e.g. 69G, 86A)", text: $groupCode)
                            .textInputAutocapitalization(.characters)
                            .focused($focusedField, equals: .group)
                        Picker("Draw Time", selection: $drawTime) {
                            ForEach(DrawTime.allCases) { time in
                                Text(time.shortLabel).tag(time)
                            }
                        }
                        HStack {
                            Text("Item Code / Type")
                            Spacer()
                            TypeCodeMenuPicker(
                                resolvedTypeCode: preview?.entry.typeCode ?? (manualTypeCode ?? "\(drawTime.rawValue)5"),
                                manualTypeCode: $manualTypeCode
                            ) { selected in
                                if let selected,
                                   let parsed = store.workspace.settings.typeMapping.parseTypeCode(selected) {
                                    drawTime = parsed.drawTime
                                }
                                refreshPreview()
                            }
                        }
                        TextField("Draw Date (DD/MM/YYYY)", text: $drawDate)
                            .focused($focusedField, equals: .date)
                    }

                    Section("Ticket Numbers") {
                        TextField("Start Ticket (e.g. 55550)", text: $rawStartText)
                            .keyboardType(.numberPad)
                            .focused($focusedField, equals: .start)
                        TextField("End Ticket in Photo (e.g. 55565)", text: $rawEndText)
                            .keyboardType(.numberPad)
                            .focused($focusedField, equals: .end)
                        Toggle("Apply +4 (5-same) / +1 (10-same) End Rule", isOn: $applyEndRule)
                    }

                    if let preview {
                        Section("Live Validation & Overlap Check") {
                            HStack {
                                Text("Type: \(preview.entry.typeCode)")
                                    .font(.headline)
                                Spacer()
                                StatusBadge(status: preview.entry.status)
                            }
                            Text("Actual Range: \(preview.entry.fromFormatted) – \(preview.entry.toFormatted)")
                                .font(.subheadline.monospacedDigit())
                            Text("Qty: \(preview.entry.totalQty) (\(preview.entry.uniqueCount) nos × \(preview.entry.seriesCount) series)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Text(preview.entry.statusMessage)
                                .font(.caption)
                                .foregroundColor(preview.entry.status == .overlapBlocked || preview.entry.status == .outOfStock ? .red : .secondary)
                        }
                    }
                }
            }
            .navigationTitle(existingEntry == nil ? "Add Entry" : "Edit Entry")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: focusedField) { newFocus in
                if newFocus != nil && linkedPhotoImage != nil {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showPhotoBanner = true
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let candidate = currentCandidate()
                        let result = store.updateOrAddManualEntry(
                            codeId: codeId,
                            candidate: candidate,
                            editingEntryId: existingEntry?.id,
                            sourcePhotoId: existingEntry?.sourcePhotoId
                        )
                        if result.entry.status != .overlapBlocked &&
                            (!store.workspace.settings.blockOutOfStockEntries || result.entry.status != .outOfStock) {
                            dismiss()
                        } else {
                            preview = result
                        }
                    }
                    .disabled(groupCode.trimmingCharacters(in: .whitespaces).isEmpty || rawStartText.isEmpty)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    if let preview {
                        Text("\(preview.entry.fromFormatted)–\(preview.entry.toFormatted) (\(preview.entry.totalQty) qty)")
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
            .sheet(isPresented: $showFullZoom) {
                if let linkedPhotoImage {
                    ZoomablePhotoView(image: linkedPhotoImage)
                }
            }
            .onAppear {
                if let existingEntry {
                    groupCode = existingEntry.groupCode
                    drawTime = existingEntry.drawTime
                    drawDate = existingEntry.drawDate
                    rawStartText = existingEntry.rawStartFormatted
                    rawEndText = existingEntry.rawEndFormatted
                    manualTypeCode = existingEntry.typeCode
                    applyEndRule = existingEntry.endOffsetApplied > 0 || store.workspace.settings.typeMapping.endOffset(for: existingEntry.seriesCount) > 0
                } else {
                    drawDate = store.workspace.settings.activeDrawDateFilter
                }
                refreshPreview()
            }
            .onChange(of: groupCode) { _ in refreshPreview() }
            .onChange(of: drawTime) { newTime in
                if let manual = manualTypeCode, manual.count > 1 {
                    manualTypeCode = "\(newTime.rawValue)\(manual.dropFirst())"
                }
                refreshPreview()
            }
            .onChange(of: drawDate) { _ in refreshPreview() }
            .onChange(of: rawStartText) { _ in refreshPreview() }
            .onChange(of: rawEndText) { _ in refreshPreview() }
            .onChange(of: manualTypeCode) { _ in refreshPreview() }
            .onChange(of: applyEndRule) { _ in refreshPreview() }
        }
    }

    private func currentCandidate() -> ParsedTicketCandidate {
        ParsedTicketCandidate(
            id: existingEntry?.id ?? UUID(),
            groupCode: groupCode.uppercased(),
            drawTime: drawTime,
            drawDate: drawDate,
            rawStartText: rawStartText,
            rawEndText: rawEndText.isEmpty ? rawStartText : rawEndText,
            spelledWordsStart: "",
            spelledWordsEnd: "",
            confidence: 1.0,
            notes: "Manual entry",
            manualTypeCode: manualTypeCode,
            sourceBlockNormRect: existingEntry?.sourceBlockNormRect,
            isIncluded: true,
            applyEndDigitRule: applyEndRule
        )
    }

    private func refreshPreview() {
        guard !groupCode.isEmpty, !rawStartText.isEmpty else {
            preview = nil
            return
        }
        preview = ValidationEngine.validate(
            candidate: currentCandidate(),
            stockItems: store.workspace.stockItems,
            existingCodes: store.workspace.sellerCodes,
            settings: store.workspace.settings,
            excludingEntryId: existingEntry?.id
        )
    }
}

struct EditCodeSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let code: SellerCode
    @State private var codeText: String = ""
    @State private var stockistName: String = ""
    @State private var isDone: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Code Details") {
                    TextField("Seller Code (e.g. BI)", text: $codeText)
                        .textInputAutocapitalization(.characters)
                    TextField("Stockist Name (e.g. BI BISWAJIT DAS)", text: $stockistName)
                        .textInputAutocapitalization(.characters)
                    Toggle("Completed (Done)", isOn: $isDone)
                }
            }
            .navigationTitle("Edit Stockist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        store.updateCode(code.id, newCode: codeText, newStockistName: stockistName, isDone: isDone)
                        dismiss()
                    }
                    .disabled(codeText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                codeText = code.code
                stockistName = code.stockistName
                isDone = code.isDone
            }
        }
    }
}
