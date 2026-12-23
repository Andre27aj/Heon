// heon — ouvre Héon depuis le Terminal, Raycast, un script…
//   heon https://exemple.com             ouvre l'adresse dans un nouvel onglet
//   heon exemple.com --space Travail     dans l'espace « Travail »
//   heon search "météo paris"            recherche
//   heon little https://exemple.com      dans Little Héon
//   heon space Travail                   va dans l'espace
//   heon new-window | private
// Tout passe par le lien heon:// que Héon déclare à macOS, sauf « heon mcp » (socket local, voir MCPServer.swift).
import Foundation

let args = Array(CommandLine.arguments.dropFirst())
func usage() -> Never {
    print("""
    heon — ouvrir Héon depuis la ligne de commande

      heon <adresse> [--space <nom>]   ouvre l'adresse dans un nouvel onglet
      heon search <texte>              recherche avec le moteur choisi dans Héon
      heon little <adresse>            ouvre dans Little Héon
      heon space <nom>                 passe dans l'espace
      heon new-window                  nouvelle fenêtre
      heon private                     fenêtre de navigation privée
      heon mcp                         serveur MCP pour Claude Desktop (à activer dans Héon › Réglages › IA)
    """)
    exit(args.isEmpty ? 1 : 0)
}
if args.first == "mcp" { MCPServer.run() }   // serveur MCP pour Claude Desktop (voir MCPServer.swift)
if args.isEmpty || args.contains("-h") || args.contains("--help") { usage() }

func q(_ s: String) -> String {
    var allowed = CharacterSet.urlQueryAllowed
    allowed.remove(charactersIn: "&+=?#")
    return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
}

var link: String
var rest = args
var space: String? = nil
if let i = rest.firstIndex(of: "--space"), i + 1 < rest.count { space = rest[i + 1]; rest.removeSubrange(i...(i + 1)) }
switch rest.first {
case "search": link = "heon://search?q=" + q(rest.dropFirst().joined(separator: " "))
case "little": link = "heon://little?url=" + q(rest.dropFirst().joined(separator: " "))
case "space": link = "heon://space?name=" + q(rest.dropFirst().joined(separator: " "))
case "new-window": link = "heon://new-window"
case "private": link = "heon://private"
default: link = "heon://open?url=" + q(rest.joined(separator: " "))
}
if let space { link += (link.contains("?") ? "&" : "?") + "space=" + q(space) }

let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
p.arguments = [link]
do { try p.run(); p.waitUntilExit(); exit(p.terminationStatus) } catch {
    FileHandle.standardError.write(Data("heon : impossible d'ouvrir Héon (\(error.localizedDescription))\n".utf8))
    exit(1)
}
