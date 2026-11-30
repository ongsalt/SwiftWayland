import CWayland
import Glibc
import SwiftWaylandCommon

struct QueuedEvent: @unchecked Sendable {
    let dispatch: () -> Void
}

// non sendable for safety
// Not `wl_event_queue`
public final class EventQueue {
    let channel: FifoQueue<QueuedEvent>
    public let connection: Connection
    public let name: String?

    init(connection: Connection, name: String?) {
        self.channel = FifoQueue()
        self.connection = connection
        self.name = name
    }

    deinit {
        channel.close()
    }
}

@available(*, unavailable)
extension EventQueue: Sendable {}

// MARK: Dispatch

extension EventQueue {
    /// Flushes outgoing requests buffered on the connection.
    @discardableResult
    public func flush() -> Int32 {
        connection.flush()
    }

    /// Routes any pending events from libwayland and dispatches all events queued
    /// for this `EventQueue` without blocking on the socket.
    ///
    /// Returns the number of events dispatched on this queue, or `-1` on error.
    @discardableResult
    public func dispatchPending() -> Int32 {
        if connection.pumpPending() < 0 {
            return -1
        }
        return drainLocal()
    }

    /// Blocks until at least one event is available for this queue, then dispatches
    /// all pending events on this queue.
    ///
    /// Returns the number of events dispatched, or `-1` on error.
    @discardableResult
    public func dispatch() -> Int32 {
        while true {
            let count = dispatchPending()
            if count != 0 { return count }
            do {
                try connection.readEventsBlocking()
            } catch {
                return -1
            }
        }
    }

    /// Returns the number of events dispatched, `0` on timeout, or `-1` on error.
    @discardableResult
    public func dispatch(timeout: Duration) -> Int32 {
        let initial = dispatchPending()
        if initial != 0 { return initial }

        do {
            if try connection.readEventsBlocking(timeout: timeout) == .timedOut {
                return 0
            }
        } catch {
            return -1
        }

        return dispatchPending()
    }

    @discardableResult
    public func roundtrip() -> Int32 {
        var done = false
        guard
            let callback = try? connection.display.sync(
                on: self,
                listener: { _ in done = true })
        else {
            return -1
        }
        defer { _ = callback }

        if connection.flush() < 0 && errno != EAGAIN {
            return -1
        }

        var totalDispatched: Int32 = 0
        while !done {
            let count = dispatchPending()
            if count < 0 { return -1 }
            totalDispatched += count
            if done { break }

            do {
                try connection.readEventsBlocking()
            } catch {
                return -1
            }
        }
        return totalDispatched
    }

    private func drainLocal() -> Int32 {
        let events = channel.takeAll()
        for event in events {
            event.dispatch()
        }
        return Int32(events.count)
    }
}
