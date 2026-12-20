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
        pipe.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil } else { buffer.append(data) }
        }
        do { try p.run() } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return Result(status: -2, output: "Impossible de lancer \(tool) : \(error.localizedDescription)")
        }
        let deadline = Date().addingTimeInterval(timeout)
        var timedOut = false
        while p.isRunning {
            if Date() > deadline { p.terminate(); timedOut = true; break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        p.waitUntilExit()
        pipe.fileHandleForReading.readabilityHandler = nil
        if let rest = try? pipe.fileHandleForReading.readToEnd() { buffer.append(rest) }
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
        private var pending = ""
        private let lock = NSLock()
        private let onLine: ((String) -> Void)?
        init(onLine: ((String) -> Void)?) { self.onLine = onLine }

        func append(_ chunk: Data) {
            lock.lock(); defer { lock.unlock() }
            data.append(chunk)
            guard let onLine, let s = String(data: chunk, encoding: .utf8) else { return }
            pending += s
            while let r = pending.firstIndex(of: "\n") {
                onLine(String(pending[..<r]))
                pending = String(pending[pending.index(after: r)...])
            }
        }

        var text: String {
            lock.lock(); defer { lock.unlock() }
            return String(decoding: data, as: UTF8.self)
        }
    }
}
