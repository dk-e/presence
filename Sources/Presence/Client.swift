import Foundation
import PresenceCore

/// Sends beats. One code path for every beat, including the one at quit.
struct Client: Sendable {
    let endpoint: URL
    let secret: String

    enum Outcome: Sendable, Equatable {
        case ok
        case unauthorized
        case http(Int)
        case unreachable
    }

    private func request(for beat: Beat) -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = beat.encoded()
        // Well under the beat interval so a hung request can't overlap the
        // next one, and under the few seconds macOS gives us before sleeping.
        request.timeoutInterval = 10
        return request
    }

    func send(_ beat: Beat) async -> Outcome {
        do {
            let (_, response) = try await URLSession.shared.data(for: request(for: beat))
            return Self.outcome((response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch {
            return .unreachable
        }
    }

    /// For the moments the process can't wait on async work — quitting,
    /// logging out. Blocks the caller for at most `timeout`.
    func sendAndWait(_ beat: Beat, timeout: TimeInterval) {
        var request = request(for: beat)
        request.timeoutInterval = timeout
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { _, _, _ in done.signal() }.resume()
        _ = done.wait(timeout: .now() + timeout)
    }

    private static func outcome(_ code: Int) -> Outcome {
        switch code {
        case 200..<300: .ok
        case 401, 403: .unauthorized
        case 0: .unreachable
        default: .http(code)
        }
    }
}
