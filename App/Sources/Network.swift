import Foundation
import Network

/// Portas do serviço Remote Pairing anunciadas por Bonjour. A porta muda quando o iPhone reinicia.
@MainActor
final class PortFinder: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    private let browser = NetServiceBrowser()
    private var services: [NetService] = []
    private var ports: [UInt16] = []

    static func search(for duration: Duration = .seconds(3)) async -> [UInt16] {
        let finder = PortFinder()
        finder.browser.delegate = finder
        finder.browser.includesPeerToPeer = true
        finder.browser.searchForServices(ofType: "_remotepairing._tcp.", inDomain: "local.")
        try? await Task.sleep(for: duration)
        finder.browser.stop()
        finder.services.forEach { $0.stop() }
        return finder.ports
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        MainActor.assumeIsolated {
            services.append(service)
            service.delegate = self
            service.resolve(withTimeout: 2.5)
        }
    }

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        MainActor.assumeIsolated {
            guard let port = UInt16(exactly: sender.port), port > 0, !ports.contains(port) else { return }
            ports.append(port)
        }
    }
}

/// O iOS não informa se a rede local foi liberada. Anunciamos um serviço próprio:
/// se conseguimos enxergá-lo, a permissão existe.
@MainActor
final class LocalNetworkPermission {
    private static let type = "_alfinete._tcp"
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var continuation: CheckedContinuation<Bool, Never>?

    func request() async -> Bool {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            let listener = try? NWListener(using: .tcp)
            listener?.service = NWListener.Service(name: UUID().uuidString, type: Self.type)
            listener?.newConnectionHandler = { $0.cancel() }
            listener?.stateUpdateHandler = { _ in }
            self.listener = listener

            let browser = NWBrowser(for: .bonjour(type: Self.type, domain: nil), using: .tcp)
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                guard !results.isEmpty else { return }
                MainActor.assumeIsolated { self?.finish(true) }
            }
            self.browser = browser

            listener?.start(queue: .main)
            browser.start(queue: .main)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(45))
                self?.finish(false)
            }
        }
    }

    private func finish(_ allowed: Bool) {
        guard let continuation else { return }
        self.continuation = nil
        listener?.cancel()
        browser?.cancel()
        listener = nil
        browser = nil
        continuation.resume(returning: allowed)
    }
}
