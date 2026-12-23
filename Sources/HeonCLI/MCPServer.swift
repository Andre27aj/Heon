// heon mcp — serveur MCP (stdio) pour Claude Desktop. Il ne fait que relayer : chaque outil est demandé à l'app Héon
// par un socket Unix local (mcp.sock dans les données de Héon, lisible par toi seul) ; c'est Héon qui vérifie qui se
// connecte et qui décide (accords, onglets privés jamais montrés, extensions toujours en pause).
// Option coupée dans Héon → pas de socket → message clair. Sur la sortie standard : seulement le protocole MCP ;
// les journaux vont sur la sortie d'erreur.
import Foundation
import HeonCore

enum MCPServer {
    static func log(_ s: String) { FileHandle.standardError.write(Data(("heon mcp : " + s + "\n").utf8)) }

    static var socketPath: String {
        let env = ProcessInfo.processInfo.environment
        if let p = env["HEON_MCP_SOCKET"], !p.isEmpty { return p }
        if let d = env["HEON_DATA_DIR"], !d.isEmpty { return (d as NSString).appendingPathComponent("mcp.sock") }
        return (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/Arco/mcp.sock")
    }

    /// Une demande à l'app (une connexion par appel). nil = Héon fermé ou option coupée.
    static func ask(_ tool: String, _ args: [String: Any]) -> (ok: Bool, text: String)? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { log("chemin du socket trop long"); return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { p in for (i, b) in bytes.enumerated() { p[i] = b }; p[bytes.count] = 0 }
        let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard ok == 0 else { return nil }
        var tv = timeval(tv_sec: 180, tv_usec: 0)   // un accord peut attendre la réponse de l'utilisateur
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        guard var line = try? JSONSerialization.data(withJSONObject: ["tool": tool, "args": args]) else { return nil }
        line.append(0x0A)
        var off = 0
        while off < line.count {
            let n = line.withUnsafeBytes { send(fd, $0.baseAddress! + off, line.count - off, 0) }
            if n <= 0 { return nil }
            off += n
        }
        var buf = Data(), chunk = [UInt8](repeating: 0, count: 65536)
        while buf.last != 0x0A && buf.count < 16_000_000 {
            let n = recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { break }
            buf.append(contentsOf: chunk[0..<n])
        }
        guard let o = (try? JSONSerialization.jsonObject(with: buf)) as? [String: Any] else {
            return buf.isEmpty ? (false, "Héon a refusé la connexion (version de heon différente ? réinstalle l’extension depuis Héon › Réglages › IA).") : nil
        }
        return (o["ok"] as? Bool == true, o["text"] as? String ?? "")
    }

    static func run() -> Never {
        log("prêt (socket : \(socketPath))")
        while let line = readLine(strippingNewline: true) {
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            if let out = MCPProtocol.handle(line: line, ask: ask) {
                FileHandle.standardOutput.write(Data((out + "\n").utf8))
            }
        }
        exit(0)
    }
}
