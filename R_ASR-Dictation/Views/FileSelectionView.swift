import SwiftUI
import UniformTypeIdentifiers

// MARK: - File Selection View

struct FileSelectionView: View {
    @Binding var selectedURLs: [URL]
    @AppStorage("selectedASRModel") private var selectedASRModel: String = APIProvider.selectedASRModel
    @Environment(\.dismiss) var dismiss
    @State private var isFileImporterPresented = false
    @State private var isHoveringDropZone = false
    @State private var isShowingAllPolicies = false

    private var currentPolicy: ASRAudioFilePolicy {
        let model = selectedASRModel.isEmpty ? APIProvider.selectedASRModel : selectedASRModel
        return ASRAudioFilePolicy.policy(for: APIProvider.providerForModel(model))
    }

    private var allowedImportTypes: [UTType] {
        var types: [UTType] = [.audio]
        for ext in ASRAudioFilePolicy.supportedInputExtensions {
            if let type = UTType(filenameExtension: ext), !types.contains(type) {
                types.append(type)
            }
        }
        return types
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text("Choose Audio Files")
                    .font(.headline)
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .pointingHandCursor()
                .buttonStyle(.bordered)
            }
            .padding()
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            // Main Content
            VStack(spacing: 16) {
                currentPolicyCard

                // Drop Zone
                Button(action: {
                    isFileImporterPresented = true
                }) {
                    VStack(spacing: 12) {
                        Image(systemName: "arrow.up.doc")
                            .font(.system(size: 32))
                            .foregroundStyle(.secondary)

                        VStack(spacing: 4) {
                            Text("Click or drop audio files here")
                                .font(.headline)
                            Text("Supports .m4a, .mp3, .wav, and other common formats (converted or split automatically when needed)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Text("You can choose several files at once")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 120)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(isHoveringDropZone ? Color.accentColor.opacity(0.1) : Color(nsColor: .controlBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(isHoveringDropZone ? Color.accentColor : Color.secondary.opacity(0.3), style: StrokeStyle(lineWidth: 2, dash: [5]))
                    )
                }
                .pointingHandCursor()
                .buttonStyle(.plain)
                .onDrop(of: [.fileURL], isTargeted: $isHoveringDropZone) { providers in
                    loadFiles(from: providers)
                    return true
                }

                // File List
                if !selectedURLs.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("\(selectedURLs.count) files selected")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Clear List") {
                                selectedURLs.removeAll()
                            }
                            .pointingHandCursor()
                            .buttonStyle(.link)
                            .font(.caption)
                        }

                        ScrollView {
                            LazyVStack(spacing: 1) {
                                ForEach(selectedURLs, id: \.self) { url in
                                    HStack {
                                        Image(systemName: "waveform")
                                            .foregroundStyle(.secondary)

                                        VStack(alignment: .leading) {
                                            Text(url.lastPathComponent)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                            Text(url.path)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }

                                        Spacer()

                                        Button(action: {
                                            if let index = selectedURLs.firstIndex(of: url) {
                                                selectedURLs.remove(at: index)
                                            }
                                        }) {
                                            Image(systemName: "xmark.circle.fill")
                                                .foregroundStyle(.secondary)
                                        }
                                        .pointingHandCursor()
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.vertical, 8)
                                    .padding(.horizontal, 12)
                                    .background(Color(nsColor: .controlBackgroundColor))
                                    .cornerRadius(6)
                                }
                            }
                        }
                        .frame(maxHeight: 200)
                        .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
                        .cornerRadius(8)
                    }
                }
            }
            .padding()
        }
        .frame(width: 580, height: selectedURLs.isEmpty ? 390 : 560)
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: allowedImportTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                let newURLs = urls.filter { newURL in
                    !selectedURLs.contains(newURL)
                }
                selectedURLs.append(contentsOf: newURLs)
            case .failure(let error):
                print("File selection error: \(error.localizedDescription)")
            }
        }
    }

    private var currentPolicyCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                Text("Current provider: \(currentPolicy.provider.displayName) · \(currentPolicy.modelDisplayName)")
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)

                Button("Compare All 5 Providers") {
                    isShowingAllPolicies = true
                }
                .pointingHandCursor()
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Native formats: \(currentPolicy.nativeFormatsLabel)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Upload limit: \(currentPolicy.limitsLabel)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(currentPolicy.behaviorSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor))
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
        )
        .popover(isPresented: $isShowingAllPolicies, arrowEdge: .bottom) {
            allPoliciesPopover
        }
    }

    private var allPoliciesPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Speech Provider Comparison")
                .font(.headline)

            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(ASRAudioFilePolicy.allASRPolicies, id: \.provider.rawValue) { policy in
                        policyRow(policy, isCurrent: policy.provider == currentPolicy.provider)
                    }
                }
            }
            .frame(maxHeight: 420)
        }
        .padding(16)
        .frame(width: 540)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func policyRow(_ policy: ASRAudioFilePolicy, isCurrent: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text("\(policy.provider.displayName) · \(policy.modelDisplayName)")
                        .font(.subheadline.weight(.semibold))
                    if isCurrent {
                        Text("Current")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.15))
                            .clipShape(Capsule())
                    }
                }

                Text("Native formats: \(policy.nativeFormatsLabel)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Upload limit: \(policy.limitsLabel)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(policy.behaviorSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(10)
        .background(isCurrent ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isCurrent ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.12), lineWidth: 1)
        )
    }

    private func loadFiles(from providers: [NSItemProvider]) {
        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url = url,
                      url.conformsToType(anyOf: ASRAudioFilePolicy.supportedInputExtensions) else { return }

                Task { @MainActor in
                    if !self.selectedURLs.contains(url) {
                        self.selectedURLs.append(url)
                    }
                }
            }
        }
    }
}

// MARK: - Private Extensions

private extension URL {
    nonisolated func conformsToType(anyOf extensions: [String]) -> Bool {
        extensions.contains(pathExtension.lowercased())
    }
}
