import Synchronization

/// A thread-safe, closable FIFO queue.
final class FifoQueue<Element: Sendable>: Sendable {
    private struct State {
        var elements: [Element] = []
        var isClosed: Bool = false
    }

    private let state = Mutex(State())

    func push(_ element: Element) {
        state.withLock { state in
            guard !state.isClosed else { return }
            state.elements.append(element)
        }
    }

    func takeAll() -> [Element] {
        state.withLock { state in
            let batch = state.elements
            state.elements = []
            return batch
        }
    }

    var isEmpty: Bool {
        state.withLock { $0.elements.isEmpty }
    }

    func close() {
        state.withLock { state in
            state.isClosed = true
            state.elements.removeAll()
        }
    }
}
