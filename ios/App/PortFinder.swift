import Foundation
import Network

/// Finds the port of this iPhone's Remote Pairing service by browsing Bonjour.
/// Asking also triggers the Local Network permission prompt the first time.
final class PortFinder {
    private let queue = DispatchQueue(label: "net.spoofme.portfinder")
    private var browser: NWBrowser?
    private var conn: NWConnection?
    private var done: ((UInt16?) -> Void)?

    static func find(timeout: TimeInterval = 6, _ completion: @escaping (UInt16?) -> Void) {
        let f = PortFinder()
        f.done = { port in DispatchQueue.main.async { completion(port) } }
        f.start()
        f.queue.asyncAfter(deadline: .now() + timeout) { f.finish(nil) }
    }

    private func start() {
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let b = NWBrowser(for: .bonjour(type: "_remotepairing._tcp", domain: "local."), using: params)
        browser = b
        b.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self, self.conn == nil else { return }
            let pick = results.first { r in r.interfaces.contains { $0.name.hasPrefix("lo") } } ?? results.first
            guard let pick else { return }
            let c = NWConnection(to: pick.endpoint, using: params)
            self.conn = c
            c.stateUpdateHandler = { [weak self, weak c] state in
                guard let self, let c else { return }
                switch state {
                case .ready, .waiting:
                    if case .hostPort(_, let port)? = c.currentPath?.remoteEndpoint, port.rawValue != 0 {
                        self.finish(port.rawValue)
                    }
                case .failed: self.finish(nil)
                default: break
                }
            }
            c.start(queue: self.queue)
        }
        b.stateUpdateHandler = { [weak self] state in if case .failed = state { self?.finish(nil) } }
        b.start(queue: queue)
    }

    private func finish(_ port: UInt16?) {
        queue.async {
            guard let d = self.done else { return }
            self.done = nil
            self.browser?.cancel(); self.conn?.cancel()
            d(port)
        }
    }
}
