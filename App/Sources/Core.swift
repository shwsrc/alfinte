import Foundation

/// Falha vinda do núcleo, já traduzida para algo que dá para resolver.
struct CoreFailure: LocalizedError, Equatable {
    enum Kind: String {
        case tunnel = "TUNNEL"
        case localNetwork = "LOCALNET"
        case port = "PORT"
        case pairing = "PAIR"
        case connect = "CONNECT"
        case developerMode = "DEVMODE"
        case files = "FILES"
        case image = "IMAGE"
        case service = "SERVICE"
        case lost = "LOST"
        case other = "ARG"
    }

    let kind: Kind
    let detail: String

    init(kind: Kind, detail: String) {
        self.kind = kind
        self.detail = detail
    }

    init(raw: String) {
        let parts = raw.split(separator: "|", maxSplits: 1).map(String.init)
        kind = parts.first.flatMap(Kind.init) ?? .other
        detail = parts.count > 1 ? parts[1] : raw
    }

    var errorDescription: String? {
        switch kind {
        case .tunnel, .port:
            return "O túnel local está desligado. Ligue o Clash Mi e volte para cá."
        case .localNetwork:
            return "Permita o acesso à rede local em Ajustes > Apps > Alfinete."
        case .pairing:
            return "O iPhone não aceitou a conexão. Confira se o túnel está ligado. Se continuar, refaça o pareamento."
        case .connect, .lost:
            return "A conexão caiu. Confira o Wi-Fi e o túnel e tente de novo."
        case .developerMode:
            return "Ative o Modo Desenvolvedor em Ajustes > Privacidade e Segurança."
        case .files:
            return "Não consegui baixar os componentes da Apple. Confira a internet e tente de novo."
        case .image:
            return "O iPhone não carregou os componentes de desenvolvedor. Confira a internet e o Modo Desenvolvedor."
        case .service, .other:
            return "O iPhone não aceitou a mudança. Tente de novo."
        }
    }
}

/// Fachada assíncrona do núcleo em Rust. As chamadas bloqueiam, então rodam em fila própria.
enum Core {
    static let hostName = "Alfinete"
    static let loopbackAddress = "10.7.0.1"

    private static let queue = DispatchQueue(label: "alfinete.core", qos: .userInitiated)

    static func open(pairing: Data, port: UInt16) async throws {
        try await run {
            pairing.withUnsafeBytes { bytes in
                alf_open(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, hostName, loopbackAddress, port)
            }
        }
    }

    static func imageReady(cryptex: Bool) async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                var ready = false
                if let failure = take(alf_image_ready(cryptex, &ready)) {
                    continuation.resume(throwing: failure)
                } else {
                    continuation.resume(returning: ready)
                }
            }
        }
    }

    static func mountImage(cryptex: Bool, directory: URL) async throws {
        try await run { alf_image_mount(cryptex, directory.path) }
    }

    static func start(latitude: Double, longitude: Double) async throws {
        try await run { alf_start(latitude, longitude) }
    }

    static func move(latitude: Double, longitude: Double) async throws {
        try await run { alf_move(latitude, longitude) }
    }

    static func stop() async throws {
        try await run { alf_stop() }
    }

    static func isAlive() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: alf_is_alive()) }
        }
    }

    static func take(_ pointer: UnsafeMutablePointer<CChar>?) -> CoreFailure? {
        guard let pointer else { return nil }
        defer { alf_string_free(pointer) }
        return CoreFailure(raw: String(cString: pointer))
    }

    private static func run(_ work: @escaping () -> UnsafeMutablePointer<CChar>?) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                if let failure = take(work()) {
                    continuation.resume(throwing: failure)
                } else {
                    continuation.resume()
                }
            }
        }
    }
}
