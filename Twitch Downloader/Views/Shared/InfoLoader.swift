import Foundation
import Observation

/// Drives a tab's "Get Info" button: runs `TwitchDownloaderCLI info` once per id and
/// keeps the result until the input changes.
@Observable
final class InfoLoader {
    enum State: Equatable {
        case idle
        case loading
        case loaded(MediaInfo)
        case failed(String)
    }

    private(set) var state: State = .idle
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var loadedID: TwitchID?

    var info: MediaInfo? {
        if case .loaded(let info) = state { return info }
        return nil
    }

    var isLoading: Bool { state == .loading }

    func load(_ id: TwitchID, environment: AppEnvironment, onLoaded: @escaping (MediaInfo) -> Void = { _ in }) {
        guard let cliURL = environment.locateCLI().url else {
            state = .failed("TwitchDownloaderCLI not found. Set its path in Settings (⌘,).")
            return
        }
        task?.cancel()
        loadedID = id
        state = .loading
        task = Task {
            do {
                let info = try await environment.infoFetcher.fetch(id, cliURL: cliURL)
                guard !Task.isCancelled, loadedID == id else { return }
                state = .loaded(info)
                onLoaded(info)
            } catch {
                guard !Task.isCancelled, loadedID == id else { return }
                state = .failed(error.localizedDescription)
            }
        }
    }

    /// Call when the input changes so stale info (and its duration limits) is dropped.
    /// Keeps the result if the input still points at the same video.
    func reset(unless id: TwitchID?) {
        if let id, id == loadedID { return }
        reset()
    }

    func reset() {
        task?.cancel()
        task = nil
        loadedID = nil
        state = .idle
    }
}
