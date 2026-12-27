import Foundation
import UIKit
import UniformTypeIdentifiers
import SwiftUI

// MARK: - LocalModelImportService
// Imports a model from the Files app (iCloud Drive, on-device, AirDrop
// staging, etc.) or from the app's own Documents folder. MLX and GGUF models
// land in HFModels and register with ModelDownloadCenter; Core AI packs are
// handed to CoreAIModelStore.
//
// Accepted inputs:
//   • An MLX folder (config.json + safetensors)
//   • A Core AI pack folder (metadata.json + .aimodel)
//   • A single GGUF file, or a folder holding a GGUF (or GGUF VLM pair)

@MainActor
final class LocalModelImportService: ObservableObject {

    static let shared = LocalModelImportService()

    private init() {}

    /// Summary returned by an explicit "Scan Files folder" pass.
    struct LocalModelScanResult: Equatable {
        struct Failure: Equatable {
            let name: String
            let reason: String
        }
        var importedNames: [String] = []
        var discoveredNames: [String] = []
        var failures: [Failure] = []
        var totalAdded: Int { importedNames.count + discoveredNames.count }
        var allAddedNames: [String] { importedNames + discoveredNames }
    }

    /// Documents subfolders the app manages itself. Never offered for import
    /// and never consumed after one.
    private static let managedDocumentsFolders: Set<String> = [
        "HFModels", "huggingface", "GGUFModels", "FastVLMModels", "LLMModels",
        "Edge0Models", "WhisperModels", "VoiceModels", "BundledVoiceModels"
    ]

    private static let managedImportRoots: [String] = [
        "HFModels", "LLMModels", "GGUFModels"
    ]

    private static func isBareCoreAIArtifact(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "aimodel" || ext == "aimodelc"
    }

    private static func sanitizeImportFolderName(_ raw: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-")
        var sanitized = raw
            .replacingOccurrences(of: " ", with: "-")
            .unicodeScalars
            .map { allowed.contains($0) ? Character($0) : Character("-") }
            .reduce(into: "") { $0.append($1) }
        while sanitized.contains("..") {
            sanitized = sanitized.replacingOccurrences(of: "..", with: "-")
        }
        sanitized = sanitized.trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
        return sanitized.isEmpty ? "Imported-model" : String(sanitized.prefix(80))
    }

    private static var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// Model folders and GGUF/Core AI files the user placed in On My iPhone ›
    /// Token AI (or that arrived in its Inbox). Importing these needs no
    /// document picker, so it keeps working on re-signed sideload installs
    /// where Files silently refuses open-in-place folder access.
    static func documentsCandidates(in baseDocuments: URL? = nil) -> [URL] {
        let fm = FileManager.default
        let docs = baseDocuments ?? documentsDirectory
        let roots = [docs, docs.appendingPathComponent("Inbox", isDirectory: true)]
        func entries(of dir: URL) -> [URL] {
            (try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: .skipsHiddenFiles
            )) ?? []
        }
        func isDirectory(_ url: URL) -> Bool {
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        func isSymbolicLink(_ url: URL) -> Bool {
            (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
        }
        var results: [URL] = []
        // List model roots themselves, up to two levels into wrapper folders,
        // so each model in a nested folder is its own choice.
        func consider(_ dir: URL, depth: Int) {
            if isSymbolicLink(dir) { return }
            if isBareCoreAIArtifact(dir)
                || isModelRoot(dir)
                || (try? CoreAIModelStore.resolvePackRoot(from: dir)) != nil {
                results.append(dir)
            } else if depth > 0 {
                for child in entries(of: dir) where !isIgnoredImportEntry(child.lastPathComponent)
                    && !isSymbolicLink(child) {
                    if isDirectory(child) {
                        consider(child, depth: depth - 1)
                    } else if child.pathExtension.lowercased() == "gguf",
                              GGUFFileClassifier.isValidStandaloneLLM(child) {
                        results.append(child)
                    } else if isBareCoreAIArtifact(child) {
                        results.append(child)
                    }
                }
            }
        }
        for root in roots {
            for entry in entries(of: root) where !managedDocumentsFolders.contains(entry.lastPathComponent)
                && entry.lastPathComponent != "Inbox"
                && !isIgnoredImportEntry(entry.lastPathComponent)
                && !isSymbolicLink(entry) {
                if isDirectory(entry) {
                    consider(entry, depth: 2)
                } else if entry.pathExtension.lowercased() == "gguf",
                          GGUFFileClassifier.isValidStandaloneLLM(entry) {
                    results.append(entry)
                } else if isBareCoreAIArtifact(entry) {
                    results.append(entry)
                }
            }
        }
        return results.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    /// Loose model files copied directly into `HFModels/`, `LLMModels/`, or
    /// `GGUFModels/`, plus unregistered model folders placed in `GGUFModels/`
    /// (which runtime loaders do not probe directly).
    static func managedLooseImportCandidates(in baseDocuments: URL? = nil) -> [URL] {
        let fm = FileManager.default
        let docs = baseDocuments ?? documentsDirectory
        func entries(of dir: URL) -> [URL] {
            (try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: .skipsHiddenFiles
            )) ?? []
        }
        func isDirectory(_ url: URL) -> Bool {
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        func isSymbolicLink(_ url: URL) -> Bool {
            (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
        }
        var results: [URL] = []
        for rootName in managedImportRoots {
            let root = docs.appendingPathComponent(rootName, isDirectory: true)
            for entry in entries(of: root) where !isIgnoredImportEntry(entry.lastPathComponent)
                && !isSymbolicLink(entry) {
                if isDirectory(entry) {
                    if isBareCoreAIArtifact(entry) {
                        results.append(entry)
                    } else if rootName == "GGUFModels" {
                        if isModelRoot(entry)
                            || (try? CoreAIModelStore.resolvePackRoot(from: entry)) != nil {
                            results.append(entry)
                        } else {
                            for child in entries(of: entry) where !isIgnoredImportEntry(child.lastPathComponent)
                                && !isSymbolicLink(child) {
                                if isDirectory(child),
                                   isBareCoreAIArtifact(child)
                                    || isModelRoot(child)
                                    || (try? CoreAIModelStore.resolvePackRoot(from: child)) != nil {
                                    results.append(child)
                                } else if !isDirectory(child),
                                          (child.pathExtension.lowercased() == "gguf"
                                              && GGUFFileClassifier.isValidStandaloneLLM(child))
                                              || isBareCoreAIArtifact(child) {
                                    results.append(child)
                                }
                            }
                        }
                    } else if isModelRoot(entry),
                              !entry.lastPathComponent.hasPrefix("local_") {
                        // A model folder the user copied into `HFModels/` or
                        // `LLMModels/` — both roots are visible in the Files
                        // app. `scanFilesFolder` filters out folders that are
                        // already tracked by the catalog so only untracked
                        // copies are imported (under a proper `local_` id).
                        results.append(entry)
                    }
                } else if entry.pathExtension.lowercased() == "gguf",
                          GGUFFileClassifier.isValidStandaloneLLM(entry) {
                    results.append(entry)
                } else if isBareCoreAIArtifact(entry) {
                    results.append(entry)
                }
            }
        }
        return results.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    /// True for sources that are already app-owned copies: the system
    /// picker's temporary copy, an item in the app's Documents outside the
    /// managed model folders, a loose `.gguf`/`.aimodel`/`.aimodelc` artifact
    /// directly inside `HFModels`/`LLMModels`/`GGUFModels`, or any entry
    /// inside `GGUFModels`. When an import uses the whole source, it is
    /// removed afterwards so a multi-GB model isn't kept twice (the in-sandbox
    /// copy is an APFS clone).
    static func ownsSource(_ url: URL, baseDocuments: URL? = nil) -> Bool {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let tmp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        if path.hasPrefix(tmp + "/") { return true }
        let docs = (baseDocuments ?? documentsDirectory).resolvingSymlinksInPath().standardizedFileURL.path
        guard path.hasPrefix(docs + "/") else { return false }
        let relative = String(path.dropFirst(docs.count + 1))
        let components = relative.split(separator: "/").map(String.init)
        guard let top = components.first else { return false }
        if !managedDocumentsFolders.contains(top) { return true }
        if top == "GGUFModels" && components.count >= 2 { return true }
        if managedImportRoots.contains(top) && components.count == 2 {
            let ext = url.pathExtension.lowercased()
            if ext == "aimodel" || ext == "aimodelc" { return true }
            if ext == "gguf" && !isLikelyDirectory(url) { return true }
        }
        return false
    }

    /// Imports a folder or file chosen from Files or `documentsCandidates()`.
    func importModel(from url: URL) async throws -> String {
        try await importModel(from: [url])
    }

    /// Copy-mode multi-selection supplies one temporary URL per file. Flat
    /// MLX/Edge0 folders can be rebuilt without an open-in-place folder grant.
    /// Returns a local id, a curated Edge0 preset id, or a Core AI selection id.
    func importModel(from urls: [URL], suppressToast: Bool = false) async throws -> String {
        guard !urls.isEmpty else {
            throw Self.importError("Choose at least one model file.", code: -5)
        }
        // The document picker hands us security-scoped URLs — must call
        // startAccessingSecurityScopedResource before reading and keep the
        // scope open until all background copies complete.
        let scoped = urls.map { $0.startAccessingSecurityScopedResource() }
        defer {
            for (url, didStart) in zip(urls, scoped) where didStart {
                url.stopAccessingSecurityScopedResource()
            }
        }

        // When a user taps "Select All" inside a folder on an external drive or
        // iCloud Drive, macOS metadata files (.DS_Store, ._*, .gitattributes,
        // __MACOSX) are often included alongside the model files. Strip those
        // transfer artifacts instead of rejecting the import, and surface a
        // clear error if any selected file is still an undownloaded iCloud stub.
        let usableURLs: [URL]
        if urls.count > 1 {
            if urls.contains(where: { Self.isICloudPlaceholder($0.lastPathComponent) }) {
                throw Self.importError(
                    "Some selected files are still stored in iCloud. Open the folder in Files and tap the download icon before importing.",
                    code: -10
                )
            }
            let filtered = urls.filter { !Self.isIgnoredImportEntry($0.lastPathComponent) }
            guard !filtered.isEmpty else {
                throw Self.importError("Choose at least one model file.", code: -5)
            }
            var names = Set<String>()
            for url in filtered {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                      !isDirectory.boolValue else {
                    throw Self.importError("Select files from inside one model folder, then tap Open.", code: -5)
                }
                let name = url.lastPathComponent
                guard names.insert(name.lowercased()).inserted else {
                    throw Self.importError("The selection contains duplicate file names. Select files from one model folder.", code: -5)
                }
            }
            usableURLs = filtered
        } else {
            if Self.isICloudPlaceholder(urls[0].lastPathComponent) {
                throw Self.importError(
                    "This file is still stored in iCloud. Open it in Files and tap the download icon before importing.",
                    code: -10
                )
            }
            usableURLs = urls
        }

        var first = usableURLs[0]
        var effectiveURLs = usableURLs
        var autoGatheredShards = false
        if usableURLs.count == 1,
           !Self.isLikelyDirectory(first),
           first.pathExtension.lowercased() == "gguf",
           Self.ownsSource(first),
           let splitInfo = GGUFFileClassifier.splitInfo(for: first.lastPathComponent) {
            let shards = LocalModelFileValidator.ggufShards(for: first)
            if shards.count > 1 {
                effectiveURLs = shards
                first = shards[0]
                autoGatheredShards = true
            }
            _ = splitInfo
        }
        let multipleFiles = effectiveURLs.count > 1
        let ownsSource = autoGatheredShards || (!multipleFiles && Self.ownsSource(first))

        // Destination under Documents/HFModels/local_<name>. Detect directories
        // without truncating dotted folder names (e.g. "Qwen3.5-9B",
        // "Bonsai-2.5") even before a File Provider materializes the folder.
        let sourceIsDirectory = !multipleFiles && Self.isLikelyDirectory(first)
        let rawName = autoGatheredShards
            ? (GGUFFileClassifier.splitInfo(for: first.lastPathComponent)?.stem ?? first.deletingPathExtension().lastPathComponent)
            : multipleFiles
            ? (Self.metadataName(forFiles: effectiveURLs) ?? "Imported-model")
            : sourceIsDirectory
            ? first.lastPathComponent
            : first.deletingPathExtension().lastPathComponent
        let cleaned = Self.sanitizeImportFolderName(rawName)

        // Fail before touching HFModels if someone passes a legacy .zip URL.
        if !multipleFiles && !sourceIsDirectory && first.pathExtension.lowercased() == "zip" {
            try await unzip(first, to: Self.documentsDirectory)
        }

        let docs = Self.documentsDirectory
        let hfModelsRoot = docs.appendingPathComponent("HFModels", isDirectory: true)
        let (folderName, dest) = try Self.resolveUniqueDestination(
            cleanedName: cleaned,
            under: hfModelsRoot
        )

        // Branch on input type. Run size estimation, free-space checks, and
        // multi-GB copies off @MainActor and inside NSFileCoordinator so
        // external USB-C drives and File Providers materialize cleanly without
        // blocking the UI.
        if multipleFiles {
            try await copySelectedFiles(effectiveURLs, cleanedName: cleaned, to: dest)
        } else {
            let source = first
            let destination = dest
            let isAppOwned = ownsSource
            let displayLabel = cleaned
            do {
                try await Task.detached(priority: .userInitiated) {
                    let fm = FileManager.default
                    let coordinator = NSFileCoordinator()
                    var coordinationError: NSError?
                    var copyError: Error?
                    coordinator.coordinate(readingItemAt: source, options: [], error: &coordinationError) { readableURL in
                        do {
                            var isDirectory: ObjCBool = false
                            guard fm.fileExists(atPath: readableURL.path, isDirectory: &isDirectory) else {
                                throw CocoaError(.fileNoSuchFile)
                            }
                            if !isAppOwned {
                                let importBytes = try Self.importByteSize(at: readableURL, isDirectory: isDirectory.boolValue)
                                try Self.ensureFreeDiskSpace(requiredBytes: importBytes, displayName: displayLabel)
                            }
                            if isDirectory.boolValue {
                                try Self.copyDirectoryFilteringJunk(
                                    from: readableURL,
                                    to: destination,
                                    displayName: displayLabel
                                )
                            } else {
                                try fm.createDirectory(at: destination, withIntermediateDirectories: true)
                                try fm.copyItem(
                                    at: readableURL,
                                    to: destination.appendingPathComponent(source.lastPathComponent)
                                )
                            }
                        } catch {
                            copyError = error
                        }
                    }
                    if let error = copyError ?? coordinationError {
                        try? fm.removeItem(at: destination)
                        throw error
                    }
                }.value
            } catch let error as CocoaError where error.code == .fileReadNoPermission {
                throw NSError(domain: "LocalImport", code: -4, userInfo: [
                    NSLocalizedDescriptionKey:
                        "Files didn't give Token AI access to “\(cleaned)”, which is common on sideloaded installs. Copy it to On My iPhone › Token AI in Files, then pick it from the Import model list."
                ])
            }
        }

        // Core AI packs (and bare .aimodel/.aimodelc artifacts) install through
        // their own store, not HFModels.
        let singleBareCoreAI = usableURLs.count == 1 && Self.isBareCoreAIArtifact(usableURLs[0])
        let resolvedCoreAIRoot = try? CoreAIModelStore.resolvePackRoot(from: dest)
        if resolvedCoreAIRoot != nil || singleBareCoreAI {
            defer { try? FileManager.default.removeItem(at: dest) }
            let importTarget: URL
            if singleBareCoreAI && !sourceIsDirectory {
                importTarget = dest.appendingPathComponent(first.lastPathComponent)
            } else {
                importTarget = dest
            }
            let manifest = try CoreAIModelStore.shared.importModel(from: importTarget)
            if ownsSource {
                Self.cleanupImportedCoreAISource(
                    original: first,
                    dest: dest,
                    resolvedPackRoot: resolvedCoreAIRoot
                )
            }
            if !suppressToast {
                ToastCenter.shared.success("Imported \(manifest.displayName)",
                                            detail: "Available in Models.")
            }
            return CoreAIInstalledModel.assistantSelectionID(for: manifest.id)
        }

        // Only a source that is itself the model root is fully consumed;
        // a wrapper may hold other models the user still wants.
        let consumesSource = ownsSource && (autoGatheredShards || Self.isModelRoot(dest))

        // Users often share a model as a folder that contains the actual
        // model directory one level down (e.g. AirDrop / zip re-wrapping adds
        // an enclosing folder). Hoist the real model root up so config.json /
        // the GGUF pair sit where the loader and the readiness check expect.
        normalizeModelLayout(at: dest)

        // Imported weights are user-restorable from their original source —
        // keep them out of iCloud backups like every downloaded model. Apply
        // AFTER `normalizeModelLayout` because hoisting replaces `dest`'s inode.
        FileManager.excludeFromBackup(dest)

        do {
            try ModelCheckpointCompatibility.validateMLXDirectory(dest)
        } catch {
            // Only remove our staging copy; preserve the user's original.
            try? FileManager.default.removeItem(at: dest)
            throw error
        }

        // Edge0 checkpoints have a native runtime only under their curated
        // identities. The artifact validators prove the exact release before
        // anything is moved into a preset destination.
        if let family = Self.validatedEdge0Family(in: dest) {
            do {
                let presetID = try await adoptValidatedEdge0(
                    at: dest, family: family, previousRepoID: nil
                )
                if consumesSource {
                    for src in (autoGatheredShards ? effectiveURLs : [first]) where Self.ownsSource(src) {
                        try? FileManager.default.removeItem(at: src)
                    }
                }
                if !suppressToast {
                    ToastCenter.shared.success("Imported \(family.displayName)",
                                                detail: "Available in Assistant.")
                }
                return presetID
            } catch {
                try? FileManager.default.removeItem(at: dest)
                throw error
            }
        }
        if Self.isEdge0ImportCandidate(in: dest) {
            let missing = Self.missingEdge0Files(in: dest)
            try? FileManager.default.removeItem(at: dest)
            let list = missing.prefix(4).joined(separator: ", ")
                + (missing.count > 4 ? " and \(missing.count - 4) more" : "")
            throw Self.importError(
                missing.isEmpty
                    ? "This Edge0 checkpoint does not match a supported release."
                    : "This Edge0 checkpoint is missing \(list). Open the model folder in Files, tap Select All, then Open.",
                code: -9
            )
        }

        let repoID = "local/\(folderName)"

        // Persist the repoID so ModelDownloadCenter.scanCustomDownloads
        // recovers the SAME id on the next launch instead of deriving a
        // different one from the folder name (the folder→repoID split is
        // lossy). Without this the imported model came back under a mismatched
        // id after a restart.
        let sidecar = dest.appendingPathComponent(".repoID")
        try? repoID.data(using: .utf8)?.write(to: sidecar, options: [.atomic])

        let downloader = HFModelDownloadManager(
            repoID: repoID, destination: dest
        )
        downloader.checkIfReady()

        // Fail loudly when the folder doesn't actually contain a usable model.
        // Previously import always reported success and registered the entry
        // even when no weights were recognized — so the user saw "Imported"
        // but the model never appeared in Installed (which filters on
        // `isReady`). Roll back the copied bytes so a half-recognized folder
        // doesn't linger as dead weight.
        guard downloader.state == .ready else {
            let missingShards = LocalModelFileValidator.missingGGUFShards(in: dest)
            try? FileManager.default.removeItem(at: dest)
            if !missingShards.isEmpty {
                let list = missingShards.prefix(3).joined(separator: ", ")
                    + (missingShards.count > 3 ? " and \(missingShards.count - 3) more" : "")
                throw NSError(domain: "LocalImport", code: -2, userInfo: [
                    NSLocalizedDescriptionKey:
                        "“\(cleaned)” is a split GGUF model missing \(list). Select all split .gguf files together or import the folder containing every shard."
                ])
            }
            throw NSError(domain: "LocalImport", code: -2, userInfo: [
                NSLocalizedDescriptionKey:
                    "Couldn't find a usable model in “\(cleaned)”. Import an MLX folder containing config.json plus .safetensors weights, a Core AI pack with metadata.json and .aimodel, a standalone text .gguf, or a vision GGUF paired with its mmproj-*.gguf file."
            ])
        }

        // Detect the real category from the files on disk (config.json's
        // architecture / file layout) instead of assuming .assistant — that
        // assumption hid imported VLMs from the vision picker.
        let category = LocalModelRegistry.category(in: dest)

        let runtime: ModelRuntime? = LocalModelFileValidator.hasValidGGUFTextModel(in: dest)
            ? .llamaCpp
            : nil

        ModelDownloadCenter.shared.registerCustom(
            repoID: repoID,
            displayName: cleaned,
            subtitle: "local · imported from Files",
            category: category,
            sizeLabel: dirSize(at: dest).formattedBytes,
            docURL: nil,
            downloader: downloader,
            runtime: runtime
        )
        LocalModelRegistry.invalidateMemoryMetadataCache()
        if let record = InstalledModelRegistry.validateDirectory(dest, repoID: repoID),
           record.validationState.isActivatable {
            InstalledModelRegistry.shared.register(record)
        }
        if consumesSource {
            for src in (autoGatheredShards ? effectiveURLs : [first]) where Self.ownsSource(src) {
                try? FileManager.default.removeItem(at: src)
            }
        }

        if !suppressToast {
            ToastCenter.shared.success("Imported \(cleaned)",
                                        detail: "Available in the model picker.")
        }
        return repoID
    }

    /// Scans the app's Files folder (`Documents/`, `Documents/Inbox/`) and
    /// managed roots (`HFModels/`, `LLMModels/`, `GGUFModels/`), imports any
    /// newly copied models, rescans local storage, and reports what was added.
    func scanFilesFolder() async -> LocalModelScanResult {
        var result = LocalModelScanResult()
        let beforeReadyIDs = Set(
            ModelDownloadCenter.shared.models.filter(\.isReady).map(\.id)
                + CoreAIModelStore.shared.installations.map(\.assistantSelectionID)
        )
        let beforeRegistryIDs = Set(
            InstalledModelRegistry.shared.records
                .filter(\.validationState.isActivatable)
                .map(\.repoID)
        )
        let docsPath = Self.documentsDirectory.standardizedFileURL.path
        let trackedPaths = Set(
            ModelDownloadCenter.shared.models.compactMap {
                $0.downloader.map { ModelStoragePaths.normalizedComparisonPath($0.destination.path) }
            }
                + InstalledModelRegistry.shared.records
                .map { ModelStoragePaths.normalizedComparisonPath($0.localURL.path) }
        )

        var seenPaths = Set<String>()
        let candidates = (Self.documentsCandidates() + Self.managedLooseImportCandidates()).filter { url in
            let normalized = ModelStoragePaths.normalizedComparisonPath(url.path)
            guard seenPaths.insert(normalized).inserted else { return false }
            // A model folder inside HFModels/LLMModels/GGUFModels that is
            // already tracked by a catalog entry, another downloader, or an
            // installed record is not a user copy — leave it alone so an
            // existing model is never duplicated into a local_ clone.
            let path = url.standardizedFileURL.path
            if path.hasPrefix(docsPath + "/"),
               let top = path.dropFirst(docsPath.count + 1).split(separator: "/").first.map(String.init),
               Self.managedImportRoots.contains(top),
               path.dropFirst(docsPath.count + 1).contains("/"),
               trackedPaths.contains(normalized) {
                return false
            }
            return true
        }

        var importedIDs = Set<String>()
        for candidate in candidates {
            do {
                let id = try await importModel(from: [candidate], suppressToast: true)
                importedIDs.insert(id)
                let displayName =
                    CoreAIModelStore.shared.installedModel(id: id)?.manifest.displayName
                    ?? ModelDownloadCenter.shared.models.first {
                        $0.id == id || $0.sourceRepoID == id
                    }?.displayName
                    ?? candidate.deletingPathExtension().lastPathComponent
                result.importedNames.append(displayName)
                // A folder copied into a managed root was cloned into
                // HFModels/local_<name> (APFS clone — no extra disk data).
                // Remove the original copy so the next scan does not import it
                // again and the model is not stored twice.
                if Self.isManagedRootDirectoryEntry(candidate),
                   let model = ModelDownloadCenter.shared.models.first(where: { $0.id == id || $0.sourceRepoID == id }),
                   let destination = model.downloader?.destination,
                   ModelStoragePaths.normalizedComparisonPath(destination.path)
                       != ModelStoragePaths.normalizedComparisonPath(candidate.path) {
                    try? FileManager.default.removeItem(at: candidate)
                }
            } catch {
                result.failures.append(
                    .init(name: candidate.lastPathComponent, reason: error.localizedDescription)
                )
            }
        }

        await ModelDownloadCenter.shared.rescanLocalStorage()
        CoreAIModelStore.shared.refresh()

        let currentReadyModels = ModelDownloadCenter.shared.models.filter(\.isReady)
        for model in currentReadyModels where !beforeReadyIDs.contains(model.id) && !importedIDs.contains(model.id) {
            result.discoveredNames.append(model.displayName)
        }
        for pack in CoreAIModelStore.shared.installations {
            let selectionID = pack.assistantSelectionID
            if !beforeReadyIDs.contains(selectionID) && !importedIDs.contains(selectionID) {
                result.discoveredNames.append(pack.manifest.displayName)
            }
        }
        // Valid on-disk records that never made it into the model library
        // stayed selectable in Chat but invisible under Models → On device.
        // The Models tab now surfaces registry records too, so report them
        // here instead of answering "No new models found".
        let currentReadyIDs = Set(currentReadyModels.map(\.id))
        var reportedNames = Set((result.importedNames + result.discoveredNames).map { $0.lowercased() })
        for record in InstalledModelRegistry.shared.records where record.validationState.isActivatable {
            if beforeRegistryIDs.contains(record.repoID) { continue }
            if importedIDs.contains(record.repoID) || currentReadyIDs.contains(record.repoID) { continue }
            guard reportedNames.insert(record.displayName.lowercased()).inserted else { continue }
            result.discoveredNames.append(record.displayName)
        }

        LocalModelRegistry.invalidateMemoryMetadataCache()
        MemoryAdvisor.invalidateFootprintCache()
        return result
    }

    /// True for a directory that sits directly inside one of the managed
    /// storage roots shown in the Files app (`HFModels/`, `LLMModels/`,
    /// `GGUFModels/`).
    static func isManagedRootDirectoryEntry(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return false }
        let docs = documentsDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard path.hasPrefix(docs + "/") else { return false }
        let comps = path.dropFirst(docs.count + 1).split(separator: "/")
        return comps.count == 2 && managedImportRoots.contains(String(comps[0]))
    }

    // MARK: - Helpers

    /// Removes the app-owned source of a Core AI import once installed.
    /// Deletes the wrapper folder too when it holds only this pack (for
    /// example `MyPack/ios/...` or `MyPack/resources/...`) so subsequent scans
    /// do not re-import it; otherwise removes just the consumed pack subtree.
    private static func cleanupImportedCoreAISource(
        original: URL,
        dest: URL,
        resolvedPackRoot: URL?
    ) {
        let fm = FileManager.default
        guard let packRoot = resolvedPackRoot else {
            try? fm.removeItem(at: original)
            return
        }
        let stdDest = dest.standardizedFileURL.path
        let stdPack = packRoot.standardizedFileURL.path
        if stdPack == stdDest {
            try? fm.removeItem(at: original)
            return
        }
        guard stdPack.hasPrefix(stdDest + "/") else { return }
        let relative = String(stdPack.dropFirst(stdDest.count + 1))
        let originalPackURL = original.appendingPathComponent(relative, isDirectory: true)
        let originalPackPath = originalPackURL.standardizedFileURL.path

        // Check whether any other model root exists inside `original` outside
        // `originalPackURL`. If none exists, delete the whole wrapper folder.
        var hasOtherModel = false
        if let enumerator = fm.enumerator(
            at: original,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let item as URL in enumerator {
                let itemPath = item.standardizedFileURL.path
                if itemPath == originalPackPath || itemPath.hasPrefix(originalPackPath + "/") {
                    enumerator.skipDescendants()
                    continue
                }
                let vals = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if vals?.isSymbolicLink == true { continue }
                if vals?.isDirectory == true {
                    if isBareCoreAIArtifact(item) || isModelRoot(item) {
                        hasOtherModel = true
                        break
                    }
                } else if isBareCoreAIArtifact(item)
                    || (item.pathExtension.lowercased() == "gguf" && GGUFFileClassifier.isValidStandaloneLLM(item)) {
                    hasOtherModel = true
                    break
                }
            }
        }
        if hasOtherModel {
            try? fm.removeItem(at: originalPackURL)
        } else {
            try? fm.removeItem(at: original)
        }
    }

    nonisolated static func importError(_ message: String, code: Int) -> NSError {
        NSError(domain: "LocalImport", code: code,
                userInfo: [NSLocalizedDescriptionKey: message])
    }

    /// True for undownloaded iCloud Drive placeholder stubs (`.name.icloud`).
    nonisolated static func isICloudPlaceholder(_ name: String) -> Bool {
        name.hasPrefix(".") && name.lowercased().hasSuffix(".icloud")
    }

    /// macOS / Windows / external-drive transfer artifacts that should never
    /// be copied into `HFModels/` or block a "Select All" import.
    nonisolated static func isIgnoredImportEntry(_ name: String) -> Bool {
        if name.hasPrefix(".") { return true }
        switch name {
        case "__MACOSX", "Thumbs.db", "desktop.ini":
            return true
        default:
            return false
        }
    }

    /// Detects directories (and directory packages like `.aimodel` / `.mlpackage`)
    /// without truncating dotted folder names such as `Qwen3.5-9B`.
    nonisolated static func isLikelyDirectory(_ url: URL) -> Bool {
        if url.hasDirectoryPath { return true }
        if let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
           values.isDirectory == true || values.isPackage == true {
            return true
        }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// Creates `hfModelsRoot` if needed and resolves a unique, symlink-safe
    /// destination inside it (`local_<cleaned>`, `local_<cleaned>-2`, …).
    /// Creating `hfModelsRoot` first ensures `/var` → `/private/var` canonical
    /// prefix checks succeed consistently on iOS.
    nonisolated static func resolveUniqueDestination(
        cleanedName: String,
        under hfModelsRoot: URL
    ) throws -> (folderName: String, url: URL) {
        let fm = FileManager.default
        try fm.createDirectory(at: hfModelsRoot, withIntermediateDirectories: true)

        var folderName = "local_\(cleanedName)"
        var dest = hfModelsRoot.appendingPathComponent(folderName)
        var suffix = 2
        while fm.fileExists(atPath: dest.path) {
            folderName = "local_\(cleanedName)-\(suffix)"
            dest = hfModelsRoot.appendingPathComponent(folderName)
            suffix += 1
        }

        let canonicalRootURL = hfModelsRoot.resolvingSymlinksInPath().standardizedFileURL
        let canonicalRoot = canonicalRootURL.path
        let canonicalDest = canonicalRootURL
            .appendingPathComponent(folderName)
            .standardizedFileURL.path
        guard !folderName.contains("/"),
              !folderName.contains(".."),
              canonicalDest.hasPrefix(canonicalRoot + "/") else {
            throw Self.importError("The model name contains invalid path characters.", code: -4)
        }
        return (folderName, dest)
    }

    nonisolated private static func ensureFreeDiskSpace(
        requiredBytes: Int64,
        displayName: String
    ) throws {
        guard requiredBytes > 0, let free = HFModelDownloadManager.freeDiskBytes(),
              free < requiredBytes + 200_000_000 else { return }
        throw Self.importError(
            "Not enough disk space to import “\(displayName)”. Need ~\((requiredBytes + 200_000_000).formattedBytes) free, only \(free.formattedBytes) available.",
            code: -3
        )
    }

    nonisolated private static func importByteSize(at url: URL, isDirectory: Bool) throws -> Int64 {
        let fm = FileManager.default
        guard isDirectory else {
            return ((try? fm.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
        }
        var total: Int64 = 0
        func walk(_ dir: URL) throws {
            let children = try fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
                options: []
            )
            for child in children {
                let name = child.lastPathComponent
                if isICloudPlaceholder(name) || isIgnoredImportEntry(name) { continue }
                let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
                if vals?.isSymbolicLink == true {
                    let target = child.resolvingSymlinksInPath()
                    total += ((try? fm.attributesOfItem(atPath: target.path))?[.size] as? NSNumber)?.int64Value ?? 0
                } else if vals?.isDirectory == true {
                    try walk(child)
                } else {
                    total += Int64(vals?.fileSize ?? 0)
                }
            }
        }
        try walk(url)
        return total
    }

    /// Recursively copies `sourceRoot` into `destinationRoot`, skipping macOS /
    /// external-drive metadata (`.DS_Store`, `._*`, `__MACOSX`, `.Spotlight-V100`,
    /// `.Trashes`, etc.), dereferencing internal file symlinks safely, skipping
    /// escaping/dangling symlinks, and failing clearly on undownloaded `.icloud`
    /// placeholder stubs.
    nonisolated static func copyDirectoryFilteringJunk(
        from sourceRoot: URL,
        to destinationRoot: URL,
        displayName: String = "model"
    ) throws {
        let fm = FileManager.default
        let canonicalRoot = sourceRoot.resolvingSymlinksInPath().standardizedFileURL.path
        try fm.createDirectory(at: destinationRoot, withIntermediateDirectories: true)

        func copyLevel(from srcDir: URL, to dstDir: URL) throws {
            let children = try fm.contentsOfDirectory(
                at: srcDir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey],
                options: []
            )
            for child in children {
                let name = child.lastPathComponent
                if isICloudPlaceholder(name) {
                    throw Self.importError(
                        "Some files in “\(displayName)” are still stored in iCloud. Open the folder in Files and tap the download icon before importing.",
                        code: -10
                    )
                }
                if isIgnoredImportEntry(name) { continue }

                let target = dstDir.appendingPathComponent(name)
                let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey])
                if vals?.isSymbolicLink == true {
                    let resolved = child.resolvingSymlinksInPath().standardizedFileURL
                    let resolvedPath = resolved.path
                    guard resolvedPath.hasPrefix(canonicalRoot + "/") else {
                        // Never follow or copy symlinks that escape the user-granted folder.
                        continue
                    }
                    var targetIsDir: ObjCBool = false
                    guard fm.fileExists(atPath: resolvedPath, isDirectory: &targetIsDir),
                          !targetIsDir.boolValue else {
                        continue
                    }
                    try fm.copyItem(at: resolved, to: target)
                } else if vals?.isDirectory == true {
                    try fm.createDirectory(at: target, withIntermediateDirectories: true)
                    try copyLevel(from: child, to: target)
                } else {
                    try fm.copyItem(at: child, to: target)
                }
            }
        }

        try copyLevel(from: sourceRoot, to: destinationRoot)
    }

    /// The picker has already copied selected files into its temporary area.
    /// Move those copies into one model directory; coordinate only URLs that
    /// are still owned by an external provider.
    private func copySelectedFiles(
        _ sources: [URL],
        cleanedName: String,
        to destination: URL
    ) async throws {
        let temporaryRoot = FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath().standardizedFileURL.path
        let temporaryCopies = sources.map {
            $0.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(temporaryRoot + "/")
        }
        let ownedFlags = sources.map { Self.ownsSource($0) }
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var requiredBytes: Int64 = 0
            for (source, isOwned) in zip(sources, ownedFlags) where !isOwned {
                requiredBytes += ((try? fm.attributesOfItem(atPath: source.path))?[.size] as? NSNumber)?.int64Value ?? 0
            }
            try Self.ensureFreeDiskSpace(requiredBytes: requiredBytes, displayName: cleanedName)
            do {
                try fm.createDirectory(at: destination, withIntermediateDirectories: true)
                for (source, temporaryCopy) in zip(sources, temporaryCopies) {
                    let target = destination.appendingPathComponent(source.lastPathComponent)
                    if temporaryCopy {
                        try fm.moveItem(at: source, to: target)
                    } else {
                        let coordinator = NSFileCoordinator()
                        var coordinationError: NSError?
                        var copyError: Error?
                        coordinator.coordinate(readingItemAt: source, options: [], error: &coordinationError) {
                            readableURL in
                            do { try fm.copyItem(at: readableURL, to: target) }
                            catch { copyError = error }
                        }
                        if let error = copyError ?? coordinationError { throw error }
                    }
                }
            } catch {
                try? fm.removeItem(at: destination)
                throw error
            }
        }.value
    }

    /// Only validated, exact Edge0 release artifacts may adopt a native
    /// preset. A Qwen architecture string by itself is insufficient.
    static func validatedEdge0Family(in directory: URL) -> Edge0ModelFamily? {
        if (try? Edge0_35BModelArtifacts.validateInstall(directory: directory)) != nil {
            return .qwen35MoE
        }
        if (try? Edge0ModelArtifacts.validate(directory: directory)) != nil {
            return .bailing8B
        }
        return nil
    }

    /// Recognize an incomplete/duplicate local Edge0 import so the startup
    /// scan cannot expose it as a generic MLX or Lens model.
    static func isEdge0ImportCandidate(in directory: URL) -> Bool {
        let fm = FileManager.default
        if let names = try? fm.contentsOfDirectory(atPath: directory.path),
           names.contains(where: {
               $0.hasPrefix("lora_edge0_") || $0.hasPrefix("prerouter_edge0_")
           }) { return true }
        let configURL = directory.appendingPathComponent("config.json")
        guard let data = try? Data(contentsOf: configURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        // Same identity the installed registry uses, so an incomplete 35B
        // selection is refused here instead of importing as a generic model.
        return Edge0_35BModelConfiguration.isEdge0Architecture(json)
    }

    /// Release files an Edge0 selection still lacks, for an actionable error.
    static func missingEdge0Files(in directory: URL) -> [String] {
        let present = Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("config.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let architectures = json["architectures"] as? [String]
        else { return present.contains("config.json") ? [] : ["config.json"] }
        let required = architectures.contains("Qwen3_5MoeForConditionalGeneration")
            ? (present.contains(Edge0_35BRepackedExperts.manifestName)
                ? Edge0_35BModelArtifacts.repackedRequiredFiles
                : Edge0_35BModelArtifacts.downloadAllowlist)
            : Edge0ModelArtifacts.requiredFiles
        return required.filter { !present.contains($0) }
    }

    /// Copy-mode picks arrive as loose temporary files with no folder name, so
    /// name the import from the model itself: the model card's "# owner/name"
    /// title, else a GGUF file name, else config.json's type and weight size.
    static func metadataName(forFiles files: [URL]) -> String? {
        func named(_ name: String) -> URL? {
            files.first { $0.lastPathComponent.caseInsensitiveCompare(name) == .orderedSame }
        }
        if let readme = named("README.md"),
           let text = try? String(contentsOf: readme, encoding: .utf8) {
            for line in text.split(separator: "\n").prefix(80) where line.hasPrefix("# ") {
                let title = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
                if let name = title.split(separator: "/").last.map(String.init),
                   !name.isEmpty, !name.contains(" ") {
                    return name
                }
            }
        }
        let ggufCandidates = files.filter {
            $0.pathExtension.lowercased() == "gguf"
                && !GGUFFileClassifier.isAuxiliaryName($0.lastPathComponent)
        }
        if let gguf = ggufCandidates.first(where: {
            !GGUFFileClassifier.isDeprioritizedName($0.lastPathComponent)
        }) ?? ggufCandidates.first {
            return gguf.deletingPathExtension().lastPathComponent
        }
        if let config = named("config.json"),
           let data = try? Data(contentsOf: config),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let modelType = json["model_type"] as? String {
            let weightBytes = files.filter { $0.pathExtension == "safetensors" }.reduce(Int64(0)) {
                $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
            let size = weightBytes > 0 ? "-\(max(1, Int((Double(weightBytes) / 1e9).rounded())))GB" : ""
            return modelType.replacingOccurrences(of: "_", with: ".") + size
        }
        return nil
    }

    /// Used by both a fresh Files import and the startup migration of an
    /// earlier HFModels/local_* import. The preset downloader is stopped and
    /// its partial destination cleared before the validated directory moves.
    func adoptValidatedEdge0(
        at source: URL, family: Edge0ModelFamily, previousRepoID: String?
    ) async throws -> String {
        guard let preset = AssistantModelCatalog.presets.first(where: { $0.repoID == family.repoID }),
              let model = ModelDownloadCenter.shared.models.first(where: {
                  $0.id == preset.id && $0.sourceRepoID == family.repoID
              }), let downloader = model.downloader else {
            throw Self.importError("The \(family.displayName) preset is unavailable in this build.", code: -6)
        }
        downloader.checkIfReady()
        guard !model.isReady else {
            throw Self.importError("\(family.displayName) is already installed. Remove the existing preset before importing another copy.", code: -7)
        }

        try await downloader.prepareForLocalImport()
        let destination = downloader.destination
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(),
                               withIntermediateDirectories: true)
        do {
            try fm.moveItem(at: source, to: destination)
            try family.repoID.data(using: .utf8)?.write(
                to: destination.appendingPathComponent(".repoID"), options: [.atomic]
            )
            FileManager.excludeFromBackup(destination)
            downloader.checkIfReady()
            guard model.isReady else {
                throw Self.importError("The imported \(family.displayName) files did not pass the preset readiness check.", code: -8)
            }
        } catch {
            if fm.fileExists(atPath: destination.path) {
                try? fm.moveItem(at: destination, to: source)
            }
            downloader.checkIfReady()
            throw error
        }

        if let previousRepoID {
            InstalledModelRegistry.shared.remove(repoID: previousRepoID)
            let settings = AppSettings.shared
            if LocalModelRegistry.storedVisionSelectionID(settings.cameraVisualModelID) == previousRepoID {
                settings.cameraVisualModelID = ""
                settings.hasPickedCameraVisualModel = false
            }
            if LocalModelRegistry.unwrapAssistantSelectionID(settings.assistantModelID) == previousRepoID {
                settings.assistantModelID = preset.id
            }
            if LocalModelRegistry.unwrapAssistantSelectionID(settings.voiceConversationModelID) == previousRepoID {
                settings.voiceConversationModelID = preset.id
            }
        }
        LocalModelRegistry.invalidateMemoryMetadataCache()
        if let record = InstalledModelRegistry.validateDirectory(destination, repoID: family.repoID),
           record.validationState.isActivatable {
            InstalledModelRegistry.shared.register(record)
        }
        return preset.id
    }

    private func dirSize(at url: URL) -> Int64 {
        (try? FileManager.default.allocatedSizeOfDirectory(at: url)) ?? 0
    }

    /// If `dest` isn't itself a model root but contains one nested up to two
    /// levels down, replaces `dest`'s contents with that nested root so the
    /// model files sit at the top level.
    private func normalizeModelLayout(at dest: URL) {
        let fm = FileManager.default
        if Self.isModelRoot(dest) { return }
        guard let found = Self.findModelRoot(under: dest, maxDepth: 2), found != dest else { return }

        // Move the discovered root aside, then swap it in for `dest`.
        let tmp = dest.deletingLastPathComponent()
            .appendingPathComponent("__import_tmp_\(dest.lastPathComponent)")
        try? fm.removeItem(at: tmp)
        do {
            try fm.moveItem(at: found, to: tmp)
            try fm.removeItem(at: dest)
            try fm.moveItem(at: tmp, to: dest)
        } catch {
            try? fm.removeItem(at: tmp)
            Diagnostics.shared.error("normalizeModelLayout failed: \(error)", category: "localimport")
        }
    }

    /// A directory is a model root if it holds an MLX `config.json`, a
    /// Diffusers `model_index.json`, a standalone text GGUF, or a complete
    /// GGUF VLM pair. Mirrors HFModelDownloadManager's readiness check.
    static func isModelRoot(_ dir: URL) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: dir.appendingPathComponent("config.json").path)
            || fm.fileExists(atPath: dir.appendingPathComponent("model_index.json").path) {
            return true
        }
        return Self.hasGGUFPair(in: dir)
            || LocalModelFileValidator.hasValidGGUFTextModel(in: dir)
    }

    static func findModelRoot(under root: URL, maxDepth: Int) -> URL? {
        if isModelRoot(root) { return root }
        guard maxDepth > 0 else { return nil }
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: .skipsHiddenFiles
        ) else { return nil }
        let sorted = entries.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        for entry in sorted where !isIgnoredImportEntry(entry.lastPathComponent) {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: entry.path, isDirectory: &isDir), isDir.boolValue {
                if let found = findModelRoot(under: entry, maxDepth: maxDepth - 1) {
                    return found
                }
            }
        }
        return nil
    }

    private static func hasGGUFPair(in dir: URL) -> Bool {
        LocalModelFileValidator.hasCompleteGGUFVLMPair(in: dir)
    }

    /// Unzip via Foundation's Process bridge isn't available on iOS, so we use
    /// NSFileCoordinator + the system "Archive Utility" style approach via the
    /// `Compression` framework. For .zip with a simple flat structure this
    /// works; complex zips should be pre-extracted on macOS.
    private func unzip(_ archive: URL, to dest: URL) async throws {
        // iOS doesn't expose a simple zip API without a third-party lib.
        // Throw WITHOUT creating the destination — the old code mkdir'd `dest`
        // first and then threw, orphaning an empty folder. (Also unreachable
        // now that .zip is no longer an accepted type.)
        throw NSError(domain: "LocalImport", code: -1, userInfo: [
            NSLocalizedDescriptionKey:
                "Zip imports aren't supported on iOS yet. Please extract on macOS first, then re-import the folder."
        ])
    }
}

// MARK: - LocalModelExportPicker
// Hands an installed model directory to the system document picker. The picker
// performs the copy directly to the user's chosen Files location, so the app
// does not create a second multi-gigabyte staging copy inside its sandbox.

struct LocalModelExportPicker: UIViewControllerRepresentable {

    let modelDirectory: URL
    let onComplete: () -> Void
    let onCancel: () -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(
            forExporting: [modelDirectory],
            asCopy: true
        )
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(
        _ uiViewController: UIDocumentPickerViewController,
        context: Context
    ) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onComplete: onComplete, onCancel: onCancel)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onComplete: () -> Void
        let onCancel: () -> Void

        init(onComplete: @escaping () -> Void, onCancel: @escaping () -> Void) {
            self.onComplete = onComplete
            self.onCancel = onCancel
        }

        func documentPicker(
            _ controller: UIDocumentPickerViewController,
            didPickDocumentsAt urls: [URL]
        ) {
            onComplete()
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}
