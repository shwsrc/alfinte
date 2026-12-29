import Foundation

enum Storage {
    static var root: URL {
        var url = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return url
    }
}

/// Chaves do pareamento. Ficam só neste iPhone e fora do backup.
enum PairingStore {
    private static var url: URL { Storage.root.appending(path: "pareamento.plist") }

    static func load() -> Data? {
        try? Data(contentsOf: url)
    }

    static func save(_ data: Data) throws {
        // Legível com a tela bloqueada, para reconectar em segundo plano.
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func delete() {
        try? FileManager.default.removeItem(at: url)
    }
}

/// Imagem de desenvolvedor assinada pela Apple. Baixada uma vez e guardada.
enum DeveloperImage {
    /// A partir do iOS 26.4 a imagem é instalada como cryptex.
    static var usesCryptex: Bool {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return version.majorVersion > 26 || (version.majorVersion == 26 && version.minorVersion >= 4)
    }

    private static var name: String { usesCryptex ? "Xcode_iOS_DDI_Cryptex" : "Xcode_iOS_DDI_Personalized" }

    private static var files: [String] {
        let common = ["BuildManifest.plist", "Image.dmg.trustcache", "Image.dmg"]
        return usesCryptex ? common + ["Image.dmg.cryptex_info", "Image.dmg.root_hash"] : common
    }

    private static var directory: URL { Storage.root.appending(path: name, directoryHint: .isDirectory) }

    static func prepare() async throws -> URL {
        let base = URL(string: "https://raw.githubusercontent.com/doronz88/DeveloperDiskImage/main/PersonalizedImages/\(name)/")!
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for file in files {
                let destination = directory.appending(path: file)
                if FileManager.default.fileExists(atPath: destination.path) { continue }
                let (temporary, response) = try await URLSession.shared.download(from: base.appending(path: file))
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                try FileManager.default.moveItem(at: temporary, to: destination)
            }
        } catch {
            throw CoreFailure(kind: .files, detail: error.localizedDescription)
        }
        return directory
    }

    /// Se a montagem falhar, a próxima tentativa baixa de novo (o iOS pode ter sido atualizado).
    static func discard() {
        try? FileManager.default.removeItem(at: directory)
    }
}
