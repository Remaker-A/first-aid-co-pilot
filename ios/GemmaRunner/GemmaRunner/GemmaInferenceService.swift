import Foundation
import LiteRTLM
import GemmaRunnerCore

@MainActor
final class GemmaInferenceService: ObservableObject {
    enum BackendChoice: String, CaseIterable, Identifiable {
        case gpu = "GPU (Metal)"
        case cpu = "CPU"

        var id: String { rawValue }

        var liteRTBackend: Backend {
            switch self {
            case .gpu: .gpu
            case .cpu: .cpu()
            }
        }
    }

    private let modelStore: ModelStore
    private let cacheDirectory: URL

    @Published private(set) var status = "Import the Gemma 4 E2B .litertlm file to begin."
    @Published private(set) var modelName: String?
    @Published private(set) var output = ""
    @Published private(set) var report: InferenceReport?
    @Published private(set) var isRunning = false

    init(fileManager: FileManager = .default) {
        let applicationSupport = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first!
        self.modelStore = ModelStore(
            applicationSupportDirectory: applicationSupport,
            bundledModelURL: Bundle.main.url(
                forResource: "gemma-4-E2B-it",
                withExtension: "litertlm"
            )
        )
        self.cacheDirectory = fileManager.urls(
            for: .cachesDirectory,
            in: .userDomainMask
        ).first!
        refreshModelState()
    }

    func importModel(from url: URL) {
        let gainedAccess = url.startAccessingSecurityScopedResource()
        defer {
            if gainedAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let imported = try modelStore.adoptModel(from: url)
            modelName = imported.lastPathComponent
            status = "Model imported. Ready to load on this iPhone."
            report = nil
            output = ""
        } catch {
            status = "Import failed: \(error.localizedDescription)"
        }
    }

    func importModelFailure(_ error: Error) {
        status = "Import failed: \(error.localizedDescription)"
    }

    func run(prompt: String, backend: BackendChoice) async {
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            status = "Enter a prompt before generating."
            return
        }

        do {
            status = "Verifying the imported model…"
            let store = modelStore
            let modelURL = try await Task.detached(priority: .userInitiated) {
                try store.importedModelURL(minimumSize: 2_000_000_000)
            }.value
            let size = try modelURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size >= 2_000_000_000 else {
                status = "The imported file is only \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)). Import the full Gemma 4 E2B model."
                return
            }

            isRunning = true
            output = ""
            report = nil
            status = "Loading \(modelURL.lastPathComponent) with \(backend.rawValue)…"
            let loadStartedAt = Date()

            try FileManager.default.createDirectory(
                at: cacheDirectory,
                withIntermediateDirectories: true
            )
            let config = try EngineConfig(
                modelPath: modelURL.path,
                backend: backend.liteRTBackend,
                cacheDir: cacheDirectory.path
            )
            let engine = Engine(engineConfig: config)
            try await engine.initialize()
            let modelReadyAt = Date()
            let conversation = try await engine.createConversation()

            status = "Generating…"
            var firstTokenAt: Date?
            var generated = ""
            for try await chunk in conversation.sendMessageStream(Message(prompt)) {
                let text = chunk.contents.compactMap { content -> String? in
                    if case let .text(value) = content {
                        return value
                    }
                    return nil
                }.joined()
                guard !text.isEmpty else { continue }
                if firstTokenAt == nil {
                    firstTokenAt = Date()
                }
                generated += text
                output = generated
            }

            let completedAt = Date()
            report = InferenceReport(
                modelLoadStartedAt: loadStartedAt,
                modelReadyAt: modelReadyAt,
                firstTokenAt: firstTokenAt ?? completedAt,
                completedAt: completedAt,
                output: generated
            )
            status = generated.isEmpty ? "Generation returned no text." : "Generation complete."
        } catch {
            status = "LiteRT-LM error: \(error.localizedDescription)"
        }
        isRunning = false
    }

    private func refreshModelState() {
        guard let model = try? modelStore.importedModelURL() else { return }
        modelName = model.lastPathComponent
        status = "Imported model found. Ready to load on this iPhone."
    }
}
