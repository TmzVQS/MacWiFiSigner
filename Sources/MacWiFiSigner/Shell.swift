import Foundation

/// Lance un outil en ligne de commande (xcrun, xcodebuild, codesign…) et rend sa sortie.
enum Shell {

    struct Result {
        let status: Int32
        let output: String
        var ok: Bool { status == 0 }
        /// Les dernières lignes, pour un message d'erreur lisible.
        func tail(_ lines: Int = 12) -> String {
            output.split(separator: "\n", omittingEmptySubsequences: true).suffix(lines).joined(separator: "\n")
        }
    }

    /// Exécute `tool` (chemin absolu) avec `args`. La sortie standard et la sortie d'erreur sont réunies.
    /// Au-delà de `timeout` secondes, l'outil est arrêté et le statut vaut -1.
    @discardableResult
    static func run(_ tool: String, _ args: [String], cwd: URL? = nil, timeout: TimeInterval = 600,
                    onLine: ((String) -> Void)? = nil) -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = cwd }
        // Xcode installé mais pas sélectionné (outils en ligne de commande seuls) : on le désigne, sans mot de passe
        if let dir = Xcode.developerDirOverride {
            p.environment = ProcessInfo.processInfo.environment.merging(["DEVELOPER_DIR": dir]) { _, n in n }
        }
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice

        let buffer = OutputBuffer(onLine: onLine)
        let ended = DispatchSemaphore(value: 0), closed = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in ended.signal() }
        pipe.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; closed.signal() } else { buffer.append(data) }
        }
        do { try p.run() } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return Result(status: -2, output: "Impossible de lancer \(tool) : \(error.localizedDescription)")
        }
        var timedOut = false
        if ended.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            p.terminate()
            // Un outil qui ignore la demande est arrêté de force
            if ended.wait(timeout: .now() + 3) == .timedOut { kill(p.processIdentifier, SIGKILL); ended.wait() }
        }
        // La fin de la sortie arrive juste après. Un processus laissé en arrière-plan par l'outil peut garder
        // le tuyau ouvert : on ne l'attend pas.
        if closed.wait(timeout: .now() + 2) == .timedOut { pipe.fileHandleForReading.readabilityHandler = nil }
        buffer.finish()
        let text = buffer.text
        return Result(status: timedOut ? -1 : p.terminationStatus,
                      output: timedOut ? text + "\n(arrêté au bout de \(Int(timeout)) s)" : text)
    }

    /// `xcrun <args>`.
    @discardableResult
    static func xcrun(_ args: [String], timeout: TimeInterval = 600, onLine: ((String) -> Void)? = nil) -> Result {
        run("/usr/bin/xcrun", args, timeout: timeout, onLine: onLine)
    }

    private final class OutputBuffer: @unchecked Sendable {
        private var data = Data()
        private var pending = Data()
        private let lock = NSLock()
        private let onLine: ((String) -> Void)?
        init(onLine: ((String) -> Void)?) { self.onLine = onLine }

        /// Découpe en octets : une lettre accentuée peut arriver en deux morceaux.
        func append(_ chunk: Data) {
            lock.lock(); defer { lock.unlock() }
            data.append(chunk)
            guard let onLine else { return }
            pending.append(chunk)
            while let end = pending.firstIndex(of: 0x0A) {
                onLine(String(decoding: pending[..<end], as: UTF8.self))
                pending = Data(pending[pending.index(after: end)...])
            }
        }

        /// La dernière ligne, si elle ne finit pas par un retour.
        func finish() {
            lock.lock(); defer { lock.unlock() }
            if let onLine, !pending.isEmpty { onLine(String(decoding: pending, as: UTF8.self)) }
            pending = Data()
        }

        var text: String {
            lock.lock(); defer { lock.unlock() }
            return String(decoding: data, as: UTF8.self)
        }
    }
}
