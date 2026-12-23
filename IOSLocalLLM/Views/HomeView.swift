import SwiftUI
import OnDeviceUI

/// Device is a secondary native workspace. Measurements come from the same host services.
struct NativeDeviceView: View {
    var onOpenMenu: (() -> Void)? = nil
    @EnvironmentObject private var store: ODStore
    @ObservedObject private var bridge = ODBridge.shared
    @ObservedObject private var center = ModelDownloadCenter.shared
    @ObservedObject private var assistant = CodingAssistantService.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.odSidebarPinned) private var sidebarPinned
    @State private var destination: Destination?
    private enum Destination: String, Identifiable {
        case diagnostics, benchmark, quality, compare, knowledge
        var id: String { rawValue }
    }
    var body: some View {
        NavigationStack {
            List {
                if store.isTipVisible(.device) {
                    // A header, because a row would clip the card's own corners.
                    Section {} header: {
                        ODGuidanceTipCard(
                            tip: .device,
                            symbol: "iphone",
                            title: "Device health & tools",
                            message: "Check live memory usage, heat, and free model storage here. Open Advanced tools below for benchmarks, model comparisons, and your Knowledge base.",
                            guideTopic: "settings"
                        )
                        .textCase(nil)
                        .listRowInsets(EdgeInsets())
                    }
                }
                Section("Current model") {
                    DisclosureGroup {
                        Text(assistant.activeSelectionID).font(.footnote).textSelection(.enabled)
                            .accessibilityLabel("Model identifier, \(assistant.activeSelectionID)")
                            .accessibilityIdentifier("device.model.identifier")
                    } label: {
                        VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                            Text(ODPresentation.modelName(assistant.activeDisplayName, compact: true))
                                .font(.body.weight(.semibold)).foregroundStyle(.primary)
                            Text("\(bridge.store.modelPhase.title) · \(bridge.store.executionLabel ?? "Unavailable")")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }.padding(.vertical, StudioSpacing.xs)
                    }
                }
                Section("Runtime") {
                    LabeledContent("App memory footprint", value: bridge.store.metrics.memoryLabel ?? "Unavailable")
                    LabeledContent("Thermal state", value: bridge.store.metrics.thermalLabel ?? "Unavailable")
                }
                Section("Storage") {
                    LabeledContent("Model files", value: ODFormat.bytes(bridge.store.metrics.modelStorageBytes ?? center.totalStorageUsed))
                    LabeledContent("Free device storage", value: bridge.store.metrics.diskFreeBytes.map(ODFormat.bytes) ?? "Unavailable")
                    Button { bridge.store.selectedTab = .models } label: {
                        HStack { Text("Models and imports"); Spacer(); Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary) }
                    }.foregroundStyle(.primary)
                }
                Section {
                    DisclosureGroup {
                        Button { destination = .diagnostics } label: {
                            HStack { Text("System diagnostics"); Spacer(); Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary) }
                        }.foregroundStyle(.primary)
                        Button { destination = .benchmark } label: {
                            HStack { Text("Benchmark"); Spacer(); Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary) }
                        }.foregroundStyle(.primary)
                        Button { destination = .quality } label: {
                            HStack { Text("Quality evaluation"); Spacer(); Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary) }
                        }.foregroundStyle(.primary)
                        Button { destination = .compare } label: {
                            HStack { Text("Compare models"); Spacer(); Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary) }
                        }.foregroundStyle(.primary)
                        Button { destination = .knowledge } label: {
                            HStack { Text("Knowledge base"); Spacer(); Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary) }
                        }.foregroundStyle(.primary)
                        Button { bridge.store.selectedTab = .apiServer } label: {
                            HStack { Text("API server"); Spacer(); Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary) }
                        }.foregroundStyle(.primary)
                    } label: {
                        Text("Advanced tools")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                    .accessibilityIdentifier("device.advanced")
                }
            }
            .listStyle(.insetGrouped).monospacedDigit()
            .scrollContentBackground(.hidden)
            .background { ODPageBackground().ignoresSafeArea() }
            .odNavigationTitle("Device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let onOpenMenu {
                    if !sidebarPinned {
                        ToolbarItem(placement: .topBarLeading) { ODAppMenuButton(action: onOpenMenu).accessibilityIdentifier("navigation.menu") }
                    }
                } else {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    ODWorkspaceHelpButton(topic: "settings", workspaceTitle: "Device")
                }
            }
            .onAppear { bridge.refresh() }
            .sheet(item: $destination) { destination in
                switch destination {
                case .diagnostics: SystemStatusView()
                case .benchmark: BenchmarkView()
                case .quality: QualityEvalView()
                case .compare: CompareView()
                case .knowledge: KnowledgeBaseView()
                }
            }
        }
    }
}

extension CodingAssistantService {
    var isFailed: Bool {
        if case .failed(let error) = state {
            return !error.localizedCaseInsensitiveContains("cancel")
        }
        return false
    }
}
