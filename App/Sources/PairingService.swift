import Darwin
import Foundation
import UIKit

/// Pareia o iPhone com o próprio app (iOS 27+). O app se anuncia como um computador;
/// a pessoa confirma em Ajustes > Privacidade e Segurança > Modo Desenvolvedor.
@MainActor
final class PairingService: ObservableObject {
    enum Phase: Equatable {
        case idle, preparing, waiting, confirming, done
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle

    private let permission = LocalNetworkPermission()
    private let keepAlive: KeepAlive
    private var service: NetService?
    private var attempt: Attempt?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    /// Sinal de cancelamento lido pela thread que espera a conexão.
    private final class Attempt: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        var isCancelled: Bool { lock.withLock { stopped } }
        func cancel() { lock.withLock { stopped = true } }
    }

    init(keepAlive: KeepAlive) {
        self.keepAlive = keepAlive
    }

    var isRunning: Bool { [.preparing, .waiting, .confirming].contains(phase) }

    func start() {
        guard !isRunning else { return }
        guard #available(iOS 27.0, *) else {
            phase = .failed("O pareamento sem computador precisa do iOS 27 ou mais novo.")
            return
        }
        phase = .preparing
        let attempt = Attempt()
        self.attempt = attempt
        keepAlive.start()
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Pareamento") { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }
        Task {
            let allowed = await permission.request()
            guard self.attempt === attempt else { return }
            guard allowed else {
                finish(.failed("Preciso da permissão de rede local e do Wi-Fi ligado. Confira em Ajustes > Apps > Alfinete."))
                return
            }
            listen(attempt)
        }
    }

    func cancel() {
        guard isRunning else { return }
        finish(.idle)
    }

    func reset() {
        if !isRunning { phase = .idle }
    }

    private func finish(_ result: Phase) {
        attempt?.cancel()
        attempt = nil
        service?.stop()
        service = nil
        keepAlive.stop()
        endBackgroundTask()
        phase = result
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func listen(_ attempt: Attempt) {
        var idPointer: UnsafeMutablePointer<CChar>?
        var txtPointer: UnsafeMutablePointer<UInt8>?
        var txtLength = 0
        guard let host = alf_pair_prepare(Core.hostName, &idPointer, &txtPointer, &txtLength),
              let idPointer, let txtPointer else {
            finish(.failed("Não consegui preparar o pareamento."))
            return
        }
        let id = String(cString: idPointer)
        let txt = Data(bytes: txtPointer, count: txtLength)
        alf_string_free(idPointer)
        alf_data_free(txtPointer, txtLength)

        guard let socket = Self.makeListener(),
              let records = try? PropertyListSerialization.propertyList(from: txt, format: nil) as? [String: String] else {
            alf_pair_free(host)
            finish(.failed("Não consegui abrir a porta de pareamento."))
            return
        }

        let service = NetService(domain: "", type: "_remotepairing-pairable-host._tcp.", name: id, port: Int32(socket.port))
        service.setTXTRecord(NetService.data(fromTXTRecord: records.mapValues { Data($0.utf8) }))
        service.publish()
        self.service = service
        phase = .waiting

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer {
                close(socket.fd)
                alf_pair_free(host)
            }
            guard let connection = Self.acceptOwnDevice(on: socket.fd, attempt: attempt) else { return }
            defer { close(connection) }
            DispatchQueue.main.async {
                guard let self, self.attempt === attempt else { return }
                self.phase = .confirming
            }

            var data: UnsafeMutablePointer<UInt8>?
            var length = 0
            let failure = Core.take(alf_pair_accept(host, connection, &data, &length))
            let pairing = data.map { Data(bytes: $0, count: length) }
            alf_data_free(data, length)

            DispatchQueue.main.async {
                guard let self, self.attempt === attempt else { return }
                guard failure == nil, let pairing else {
                    self.finish(.failed("O pareamento não terminou. Tente de novo."))
                    return
                }
                do {
                    try PairingStore.save(pairing)
                    self.finish(.done)
                } catch {
                    self.finish(.failed("Não consegui salvar o pareamento."))
                }
            }
        }
    }

    /// Só aceita conexão vinda deste mesmo iPhone.
    nonisolated private static func acceptOwnDevice(on fd: Int32, attempt: Attempt) -> Int32? {
        while !attempt.isCancelled {
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor, 1, 400) > 0 else { continue }
            let connection = accept(fd, nil, nil)
            guard connection >= 0 else { continue }
            if let peer = address(of: connection, using: getpeername),
               let local = address(of: connection, using: getsockname), peer == local {
                return connection
            }
            close(connection)
        }
        return nil
    }

    nonisolated private static func address(
        of fd: Int32,
        using query: (Int32, UnsafeMutablePointer<sockaddr>?, UnsafeMutablePointer<socklen_t>?) -> Int32
    ) -> in_addr_t? {
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let status = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { query(fd, $0, &length) }
        }
        return status == 0 ? address.sin_addr.s_addr : nil
    }

    nonisolated private static func makeListener() -> (fd: Int32, port: UInt16)? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_ANY
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ready = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length) == 0 && Darwin.listen(fd, 4) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        guard ready else {
            close(fd)
            return nil
        }
        return (fd, UInt16(bigEndian: address.sin_port))
    }
}
