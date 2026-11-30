import Foundation
import Testing

@testable import WaylandClient

// Requires a running Wayland compositor ($WAYLAND_DISPLAY must be set).
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["WAYLAND_DISPLAY"] != nil))
struct EventQueueTests {

    @Test("objects created with a queue are assigned to that queue")
    func proxyIsAssignedToQueue() throws {
        let connection = Connection()
        let queue = connection.createEventQueue(name: "test-queue")

        let registry = try connection.display.getRegistry(on: queue)
        #expect(registry.inner.queue === queue.channel)

        // The display itself has no Swift queue attached
        #expect(connection.display.inner.queue == nil)
    }

    @Test("events on a queue are only dispatched by that queue")
    func eventsDispatchOnOwnQueue() throws {
        let connection = Connection()
        let queueA = connection.createEventQueue(name: "queue-a")
        let queueB = connection.createEventQueue(name: "queue-b")

        var doneA = false
        let callback = try connection.display.sync(on: queueA) { _ in doneA = true }
        _ = callback

        // Reads replies off the socket and routes them, but must not dispatch queueA
        queueB.roundtrip()
        #expect(!doneA)

        queueA.dispatchPending()
        #expect(doneA)
    }

    @Test("registry globals arrive through queue roundtrip")
    func registryOnQueue() throws {
        let connection = Connection()
        let queue = connection.createEventQueue()

        var globals: [String] = []
        let registry = try connection.display.getRegistry(on: queue) { event in
            if case .global(_, let interface, _) = event {
                globals.append(interface)
            }
        }

        queue.roundtrip()
        #expect(globals.contains("wl_compositor"))
        _ = registry
    }

    @Test("separate queues dispatch independently")
    func separateQueuesDispatchIndependently() throws {
        let connection = Connection()
        let queueA = connection.createEventQueue(name: "a")
        let queueB = connection.createEventQueue(name: "b")

        var onA = false
        var onB = false
        let cbA = try connection.display.sync(on: queueA) { _ in onA = true }
        let cbB = try connection.display.sync(on: queueB) { _ in onB = true }

        queueB.roundtrip()
        #expect(onB)
        #expect(!onA)

        queueA.dispatchPending()
        #expect(onA)
        _ = (cbA, cbB)
    }

    @Test("a queue and its channel are released once proxies are dropped")
    func queueReleasedWithProxies() throws {
        let connection = Connection()
        weak var weakQueue: EventQueue?
        weak var weakChannel: FifoQueue<QueuedEvent>?
        do {
            let queue = connection.createEventQueue()
            weakQueue = queue
            weakChannel = queue.channel
            var done = false
            let cb = try connection.display.sync(on: queue) { _ in done = true }
            let registry = try connection.display.getRegistry(on: queue)
            queue.roundtrip()
            #expect(done)
            _ = (cb, registry)
        }
        #expect(weakQueue == nil)
        #expect(weakChannel == nil)
    }

    @Test("dropping EventQueue closes its channel so surviving proxies drop future events")
    func droppedQueueClosesChannel() throws {
        let connection = Connection()
        let helperQueue = connection.createEventQueue(name: "helper")

        var fired = false
        let survivingCallback: WlCallback
        do {
            let ephemeralQueue = connection.createEventQueue(name: "ephemeral")
            survivingCallback = try connection.display.sync(on: ephemeralQueue) { _ in
                fired = true
            }
        }

        // Event arrives after ephemeralQueue was dropped; must not crash or fire
        helperQueue.roundtrip()
        #expect(!fired)
        _ = survivingCallback
    }

    @Test("multiple actors concurrently roundtrip their own non-Sendable EventQueues")
    func multiActorConcurrentRoundtrips() async throws {
        actor QueueWorker {
            let connection: Connection
            let queue: EventQueue
            var received: Int = 0

            init(connection: Connection, name: String) {
                self.connection = connection
                self.queue = connection.createEventQueue(name: name)
            }

            func performSyncs(count: Int) throws -> Int {
                for _ in 0..<count {
                    let cb = try connection.display.sync(on: queue) { _ in
                        self.received += 1
                    }
                    queue.roundtrip()
                    _ = cb
                }
                return received
            }
        }

        let connection = Connection()
        let workerCount = 4
        let syncsPerWorker = 10

        let workers = (0..<workerCount).map { i in
            QueueWorker(connection: connection, name: "worker-\(i)")
        }

        let results = try await withThrowingTaskGroup(of: Int.self) { group in
            for worker in workers {
                group.addTask {
                    try await worker.performSyncs(count: syncsPerWorker)
                }
            }

            var totals: [Int] = []
            for try await total in group {
                totals.append(total)
            }
            return totals
        }

        #expect(results.count == workerCount)
        #expect(results.allSatisfy { $0 == syncsPerWorker })
    }
}
