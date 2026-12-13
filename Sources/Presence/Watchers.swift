import Foundation
import Network

/// Fires when the network comes back, so a failed beat is retried at once
/// rather than after its backoff. Most useful right after waking, when the
/// first beat usually beats Wi-Fi to the punch.
@MainActor
final class NetworkMonitor {
    var cameBack: (() -> Void)?

    private let monitor = NWPathMonitor()
    private var wasSatisfied = true

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                defer { self.wasSatisfied = satisfied }
                if satisfied && !self.wasSatisfied { self.cameBack?() }
            }
        }
        monitor.start(queue: .main)
    }
}

/// Watches the config's folder, so edits take effect without a restart.
///
/// The folder rather than the file: editors save by writing a new file and
/// renaming it over the old one, which would orphan a watch on the file.
@MainActor
final class ConfigWatcher {
    var changed: (() -> Void)?

    private var source: DispatchSourceFileSystemObject?
    private var pending: Task<Void, Never>?

    func watch(_ file: URL) {
        source?.cancel()
        source = nil

        let folder = file.deletingLastPathComponent().path
        let descriptor = open(folder, O_EVTONLY)
        guard descriptor >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .rename, .delete],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.debounce() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
    }

    /// A save is several events in quick succession; act once they settle.
    private func debounce() {
        pending?.cancel()
        pending = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            changed?()
        }
    }
}
