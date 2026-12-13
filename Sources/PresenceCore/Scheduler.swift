import Foundation

/// The parts of your state that are worth an immediate beat when they change.
///
/// The frontmost app is deliberately not in here: app switches are constant,
/// and reporting each one would multiply writes for little gain. It rides
/// along with the next regular beat instead.
public struct Snapshot: Equatable, Sendable {
    public var afk: Bool
    public var call: Bool
    public var focus: Bool

    public init(afk: Bool, call: Bool = false, focus: Bool = false) {
        self.afk = afk
        self.call = call
        self.focus = focus
    }
}

/// Decides when to beat. Pure, so it can be tested without clocks or sockets.
///
/// The app checks local state every few seconds — that's free — and only goes
/// to the network when this says so:
///
/// - **on a change** (sat down, walked off, locked the screen, joined a call),
///   so the site reacts in seconds rather than at the next interval;
/// - **on the interval**, to keep the server's TTL topped up — every
///   `activeInterval` while active, and less often while away, since nothing
///   about an idle Mac is changing;
/// - **after a failure**, on a short backoff, so a wake before Wi-Fi is back
///   costs seconds rather than a whole interval.
public struct Scheduler: Sendable {
    public var activeInterval: TimeInterval
    public var idleInterval: TimeInterval

    /// How many intervals a beat stays valid for. Five means four beats in a
    /// row can fail — flaky Wi-Fi, a cold-starting deploy — before the site
    /// gives up on you.
    public static let ttlMultiplier: Double = 5

    private(set) public var lastSent: (snapshot: Snapshot, at: Date)?
    private(set) public var lastAttempt: Date?
    private(set) public var failures = 0

    public init(activeInterval: TimeInterval) {
        self.activeInterval = activeInterval
        // Three times slower while away. A crash while idle then takes longer
        // to show as offline, but nothing visible depends on it being quick.
        self.idleInterval = activeInterval * 3
    }

    public func interval(for snapshot: Snapshot) -> TimeInterval {
        snapshot.afk ? idleInterval : activeInterval
    }

    public func ttl(for snapshot: Snapshot) -> Int {
        Int(interval(for: snapshot) * Self.ttlMultiplier)
    }

    /// 5s, 10s, 20s, 40s… capped at the normal interval.
    public func backoff(for snapshot: Snapshot) -> TimeInterval {
        let exponent = Double(max(failures - 1, 0))
        return min(5 * pow(2, exponent), interval(for: snapshot))
    }

    public func shouldBeat(now: Date, snapshot: Snapshot) -> Bool {
        if failures > 0, let lastAttempt {
            return now.timeIntervalSince(lastAttempt) >= backoff(for: snapshot)
        }
        guard let lastSent else { return true }
        if lastSent.snapshot != snapshot { return true }
        return now.timeIntervalSince(lastSent.at) >= interval(for: snapshot)
    }

    public mutating func attempted(at now: Date) {
        lastAttempt = now
    }

    public mutating func succeeded(_ snapshot: Snapshot, at now: Date) {
        lastSent = (snapshot, now)
        failures = 0
    }

    public mutating func failed() {
        failures += 1
    }

    /// Forget everything, so the next check beats straight away. For waking,
    /// resuming, or the network coming back.
    public mutating func reset() {
        lastSent = nil
        lastAttempt = nil
        failures = 0
    }

    /// Retry now rather than waiting out the backoff — the network just came
    /// back, so the next attempt has a real chance.
    public mutating func skipBackoff() {
        if failures > 0 { lastAttempt = nil; failures = 0; lastSent = nil }
    }
}
