import SwiftUI
import UniformTypeIdentifiers

// MARK: - KnowledgeBaseView
//
// Manage the on-device RAG corpus: add files / pasted text, toggle whether the
// assistant grounds answers in it, and remove documents. Everything is indexed
// and searched locally (NaturalLanguage embeddings) — nothing is uploaded.

struct KnowledgeBaseView: View {
    @ObservedObject private var kb = KnowledgeBaseService.shared
    @Environment(\.koduTheme) private var T
    @Environment(\.dismiss) private var dismiss

    @State private var showImporter = false
    @State private var showPaste = false
    @State private var pasteText = ""
    @State private var pasteName = ""
    @State private var showClearConfirm = false

    var body: some View {
        NavigationStack {
            List {
                if !kb.isAvailable { unavailableCard }
                toggleCard
                addStrip
                if kb.isIndexing {
                    indexingRow
                    Button("Cancel import") { kb.cancelImports() }.frame(minHeight: 44)
                }
                documentsList
            }
            .listStyle(.insetGrouped).scrollContentBackground(.hidden)
            .background(StudioPageBackground())
            .navigationTitle("Knowledge Base")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                if !kb.documents.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button(role: .destructive) { showClearConfirm = true } label: {
                            Image(systemName: "trash")
                        }
                        .accessibilityLabel("Remove all documents")
                    }
                }
            }
            // These are files the user imported by hand and the app never
            // uploads anywhere — there is no copy to restore from, so a bare
            // toolbar trash icon cannot be the whole interaction.
            .confirmationDialog(
                "Remove all \(kb.documents.count) documents?",
                isPresented: $showClearConfirm,
                titleVisibility: .visible
            ) {
                Button("Remove all", role: .destructive) {
                    kb.clear()
                    HapticManager.impact(.medium)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The assistant will stop grounding answers in them. You'd need to import the files again.")
            }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [.plainText, .text, .sourceCode, .json, .pdf, .data],
                          allowsMultipleSelection: true) { result in
                handleImport(result)
            }
            .sheet(isPresented: $showPaste) { pasteSheet }
        }
    }

    // MARK: - Cards

    private var unavailableCard: some View {
        VStack(alignment: .leading, spacing: StudioSpacing.xs) {
            Text("On-device embeddings unavailable")
                .font(T.sans(14, .semibold)).foregroundColor(T.bad)
            Text("No local embedding model is available for \(kb.languageName), so the Knowledge Base can't index text here.")
                .font(T.mono(10)).foregroundColor(T.ink3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(StudioSpacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: StudioRadius.panel).fill(T.bad.opacity(0.10)))
    }

    private var toggleCard: some View {
        VStack(alignment: .leading, spacing: StudioSpacing.s) {
            Toggle(isOn: $kb.isEnabled) {
                VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                    Text("Use in answers")
                        .font(T.sans(15, .semibold)).foregroundColor(T.ink)
                    Text("The assistant grounds replies in your files and cites them — fully offline.")
                        .font(T.mono(9)).foregroundColor(T.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(T.accent)
            .disabled(!kb.isAvailable)
        }
        .padding(StudioSpacing.m)
        .kGlass(cornerRadius: StudioRadius.panel, fallbackFill: T.surface)
    }

    private var addStrip: some View {
        HStack(spacing: StudioSpacing.s) {
            actionButton(icon: "doc.badge.plus", label: "Add files") { showImporter = true }
            actionButton(icon: "text.cursor", label: "Paste text") {
                pasteText = ""; pasteName = ""; showPaste = true
            }
        }
        .disabled(!kb.isAvailable)
        .opacity(kb.isAvailable ? 1 : 0.5)
    }

    private func actionButton(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: { action(); HapticManager.impact(.light) }) {
            HStack(spacing: StudioSpacing.xs) {
                Image(systemName: icon)
                Text(label).font(T.sans(15, .semibold))
            }
            .foregroundColor(T.onAccentFill)
            .frame(maxWidth: .infinity)
            .padding(.vertical, StudioSpacing.m)
            .background(RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous).fill(T.roseHi))
        }
        .buttonStyle(.plain)
    }

    private var indexingRow: some View {
        HStack(spacing: StudioSpacing.s) {
            ProgressView().tint(T.accent)
            Text("Indexing…").font(T.mono(11)).foregroundColor(T.ink2)
            Spacer()
        }
        .padding(.horizontal, StudioSpacing.xs)
    }

    @ViewBuilder
    private var documentsList: some View {
        if kb.documents.isEmpty {
            VStack(spacing: StudioSpacing.s) {
                Image(systemName: "books.vertical")
                    .font(.system(.title, weight: .light)).foregroundColor(T.ink4)
                Text("No documents yet")
                    .font(T.sans(14, .semibold)).foregroundColor(T.ink2)
                Text("Add files or paste text to chat with your own content.")
                    .font(T.mono(10)).foregroundColor(T.ink3)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, StudioSpacing.section)
        } else {
            VStack(alignment: .leading, spacing: StudioSpacing.s) {
                HStack {
                    Text("DOCUMENTS").font(T.mono(10, .semibold)).foregroundColor(T.ink3).tracking(0.6)
                    Spacer()
                    Text("\(kb.totalChunks) chunks").font(T.mono(9)).foregroundColor(T.ink3)
                }
                ForEach(kb.documents) { doc in documentRow(doc) }
            }
        }
    }

    private func documentRow(_ doc: KBDocument) -> some View {
        HStack(alignment: .top, spacing: StudioSpacing.m) {
            Image(systemName: "doc.text")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(T.accent2)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: StudioRadius.panel).fill(T.accent2Soft))
            VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                Text(doc.name).font(T.sans(14, .semibold)).foregroundColor(T.ink).lineLimit(1)
                Text("\(doc.chunkCount) chunks · \(Int64(doc.byteCount).formattedBytes)")
                    .font(T.mono(9)).foregroundColor(T.ink3)
            }
            Spacer(minLength: 0)
            Button {
                kb.removeDocument(doc.id); HapticManager.impact(.light)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 13))
                    .foregroundColor(T.bad)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .accessibilityLabel("Remove document")
            }
            .buttonStyle(.plain)
        }
        .padding(StudioSpacing.m)
        .kGlass(cornerRadius: StudioRadius.action, fallbackFill: T.surface)
    }

    // MARK: - Paste sheet

    private var pasteSheet: some View {
        NavigationStack {
            ZStack {
                StudioPageBackground()
                VStack(spacing: StudioSpacing.m) {
                    TextField("Name (e.g. Project notes)", text: $pasteName)
                        .font(T.sans(15)).padding(StudioSpacing.m)
                        .background(RoundedRectangle(cornerRadius: StudioRadius.panel).fill(T.surface))
                    TextEditor(text: $pasteText)
                        .font(T.mono(12)).scrollContentBackground(.hidden)
                        .padding(StudioSpacing.s)
                        .background(RoundedRectangle(cornerRadius: StudioRadius.panel).fill(T.surface))
                        .frame(minHeight: 220)
                    Spacer()
                }
                .padding(StudioSpacing.l)
            }
            .navigationTitle("Paste text")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showPaste = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        let name = pasteName.trimmingCharacters(in: .whitespaces).isEmpty
                            ? "Pasted text" : pasteName
                        let text = pasteText
                        showPaste = false
                        Task { await kb.addDocument(name: name, text: text) }
                    }
                    .disabled(pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    // MARK: - Import

    private func handleImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        Task {
            for url in urls {
                do {
                    let ext = url.pathExtension.lowercased()
                    let utType = UTType(filenameExtension: ext)
                    if ext == "pdf" || utType == .pdf {
                        let attachment = try await FileAttachmentService.read(url)
                        if let pages = attachment.pdfPages {
                            await kb.addPDFDocument(name: attachment.displayName, pages: pages)
                        } else {
                            await kb.addDocument(name: attachment.displayName, text: attachment.extractedText)
                        }
                    } else {
                        let file = try await KnowledgeBaseService.readTextFile(at: url)
                        if file.truncated {
                            ToastCenter.shared.info(
                                "\(file.name) was truncated",
                                detail: "Indexed the first \(KnowledgeBaseService.maxCharsPerDoc.formatted()) characters."
                            )
                        }
                        await kb.addDocument(name: file.name, text: file.text)
                    }
                } catch {
                    ToastCenter.shared.error("Couldn't read \(url.lastPathComponent)",
                                             detail: error.localizedDescription)
                }
            }
        }
    }
}
