import Foundation

/// Home-level app data lives outside the usual macOS Library locations.
enum UninstallHomeData {
    // Only verified, complete bundle IDs may supply a product-name alias.
    // Components of an arbitrary ID are not evidence of directory ownership.
    private static let aliases: [String: Set<String>] = [
        "com.codearts.work": ["codearts"],
        "com.amazon.quickwork.mac": ["quickwork"],
    ]
    private static let sharedNames: Set<String> = [
        "app", "apps", "mac", "macos", "osx", "desktop", "client", "work",
        "config", "cache", "local", "share", "state", "support", "helper",
        "ssh", "aws", "azure", "gnupg", "kube", "npm", "cargo", "bun",
    ]

    static func candidates(appName: String, bundleID: String, home: URL) -> [URL] {
        // This parameter is an app's CFBundleIdentifier, not a plist filename.
        // Daemon preferences and malformed IDs cannot establish app ownership.
        let components = bundleID.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count >= 2, components.allSatisfy({ component in
            !component.isEmpty && component.unicodeScalars.allSatisfy {
                CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-").contains($0)
            }
        }) else { return [] }
        let identity = bundleID.lowercased()
        let name = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var names = aliases[identity] ?? []
        // Match complete display names; never split words or bundle components.
        if name != identity, isSafeName(name) {
            for variant in [name, name.replacingOccurrences(of: " ", with: "-"),
                            name.replacingOccurrences(of: " ", with: "")] where isSafeName(variant) {
                names.insert(variant)
            }
        }

        let hiddenNames = Set(names.flatMap { [".\($0)", ".\($0).json", ".\($0).json.bak"] })
            .union([".\(identity)"])
        let xdgNames = names.union([identity])
        let roots: [(URL, Set<String>)] = [
            (home, hiddenNames),
            (home.appendingPathComponent(".config"), xdgNames),
            (home.appendingPathComponent(".cache"), xdgNames),
            (home.appendingPathComponent(".local/share"), xdgNames),
            (home.appendingPathComponent(".local/state"), xdgNames),
        ]
        var results: [URL] = []
        for (root, expected) in roots {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.isSymbolicLinkKey]) else { continue }
            for entry in entries where expected.contains(entry.lastPathComponent.lowercased()) {
                // A link can point at another product's data even inside home.
                guard let values = try? entry.resourceValues(forKeys: [.isSymbolicLinkKey]),
                      values.isSymbolicLink == false else { continue }
                results.append(entry)
            }
        }
        return results.sorted { $0.path < $1.path }
    }

    private static func isSafeName(_ name: String) -> Bool {
        name.count >= 3 && !name.hasPrefix(".") && !name.contains("..")
            && !sharedNames.contains(name)
            && name.unicodeScalars.allSatisfy {
                CharacterSet.alphanumerics.contains($0) || " -_.".unicodeScalars.contains($0)
            }
    }
}
