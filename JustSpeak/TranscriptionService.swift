import Foundation

enum TranscriptionServiceError: LocalizedError, Sendable {
    case modelNotDownloaded
    case modelSetupFailed(String)
    case transcriptionFailed(String)

    var errorDescription: String? {
        switch self {
        case .modelNotDownloaded:
            return "The Parakeet model is not downloaded."
        case .modelSetupFailed(let message), .transcriptionFailed(let message):
            return message
        }
    }
}

final class TranscriptionService {
    static let shared = TranscriptionService()

    private let engine: CoreMLTranscriptionEngine
    private var ready = false
    private var loadingCachedModel = false

    init(engine: CoreMLTranscriptionEngine = CoreMLTranscriptionEngine()) {
        self.engine = engine
    }

    var isReady: Bool {
        ready
    }

    /// Recordings made while the cached model loads are transcribed once it is usable.
    var canTranscribe: Bool {
        ready || loadingCachedModel
    }

    var isModelDownloaded: Bool {
        engine.isModelDownloaded
    }

    /// Calls `onReady` as soon as dictation works, which can be long before this returns.
    func initialize(onReady: @escaping @MainActor @Sendable () -> Void) async throws {
        ready = false
        loadingCachedModel = true
        defer { loadingCachedModel = false }

        let markReady: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, !ready else { return }
            ready = true
            onReady()
        }

        do {
            try await engine.initialize(onCpuReady: markReady)
            markReady()
        } catch {
            throw TranscriptionServiceError.modelSetupFailed(error.localizedDescription)
        }
    }

    func downloadModelIfNeeded(
        progress: @escaping @MainActor @Sendable (ModelSetupProgress) -> Void,
        completion: @escaping @MainActor @Sendable (Result<Void, Error>) -> Void
    ) {
        ready = false
        let (progressStream, progressContinuation) =
            AsyncStream<ModelSetupProgress>.makeStream()
        let progressDelivery = Task {
            for await setupProgress in progressStream {
                progress(setupProgress)
            }
        }

        Task { [weak self] in
            guard let self else {
                progressContinuation.finish()
                await progressDelivery.value
                return
            }

            let result: Result<Void, Error>
            do {
                try await engine.downloadAndInitialize { setupProgress in
                    progressContinuation.yield(setupProgress)
                }
                ready = true
                result = .success(())
            } catch {
                ready = false
                result = .failure(
                    TranscriptionServiceError.modelSetupFailed(error.localizedDescription)
                )
            }

            progressContinuation.finish()
            await progressDelivery.value
            completion(result)
        }
    }

    func updateVocabulary(_ entries: [VocabularyEntry]) async throws -> Int? {
        try await engine.updateVocabulary(entries)
    }

    func transcribe(audioFile: URL) async throws -> String {
        guard canTranscribe else {
            throw TranscriptionServiceError.modelNotDownloaded
        }

        do {
            return try await engine.transcribe(audioFile: audioFile)
        } catch {
            throw TranscriptionServiceError.transcriptionFailed(error.localizedDescription)
        }
    }
}
