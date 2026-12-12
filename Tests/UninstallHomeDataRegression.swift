import Foundation

// Run with:
// swiftc Sources/Moppet/Core/Modules/UninstallHomeData.swift Tests/UninstallHomeDataRegression.swift -o /tmp/moppet-home-data-regression
// /tmp/moppet-home-data-regression
@main
struct UninstallHomeDataRegression {
    static func main() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("moppet-home-data-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }

        let directories = [
            ".codearts", ".codearts-old", ".codebuddy", ".codearts-mem", ".claude", ".ssh",
            ".config/CodeArts", ".config/codebuddy", ".cache/codearts",
            ".local/share/codearts", ".local/state/com.codearts.work", ".config/code-arts-pro", ".quickwork",
        ]
        for path in directories {
            try fm.createDirectory(at: home.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        for path in [".codearts.json", ".codearts.json.bak", ".codebuddy.json"] {
            try Data("fixture".utf8).write(to: home.appendingPathComponent(path))
        }
        func paths(_ name: String, _ bundle: String = "com.codearts.work") -> Set<String> {
            Set(UninstallHomeData.candidates(appName: name, bundleID: bundle, home: home)
                .map { $0.pathComponents.drop(while: { $0 != home.lastPathComponent }).dropFirst().joined(separator: "/") })
        }
        let expected: Set<String> = [
            ".codearts", ".codearts.json", ".codearts.json.bak", ".config/CodeArts",
            ".cache/codearts", ".local/share/codearts", ".local/state/com.codearts.work",
        ]
        precondition(paths("CodeArts") == expected, "CodeArts home/XDG data mismatch: \(paths("CodeArts").sorted())")
        precondition(paths("com.codearts.work") == expected, "Bundle-only AI tool requests must find CodeArts data")
        precondition(paths("CODEARTS") == expected, "Product-name matching must ignore case")
        precondition(paths("CodeBuddy", "com.example.codebuddy") == [".codebuddy", ".codebuddy.json", ".config/codebuddy"],
                     "Other AI tools must use their own complete name")
        precondition(paths("Code Arts Pro", "com.example.editor") == [".config/code-arts-pro"],
                     "Full multiword names may use hyphens without matching individual words")
        precondition(paths("快捷工作", "com.amazon.QuickWork.mac") == [".quickwork"],
                     "Preference bundle ID must associate QuickWork despite a localized display name")
        precondition(paths("com.amazon.QuickWork.mac", "com.amazon.QuickWork.mac") == [".quickwork"],
                     "Bundle-only scans must ignore the mac suffix")
        precondition(paths("Unknown", "com.example.unknown").isEmpty, "Unrelated apps must not inherit AI data")
        for invalid in ["../codearts", ".ssh", "CodeArts/../../", "", ".."] {
            precondition(paths(invalid, "com.example.invalid").isEmpty, "Unsafe names must not generate paths")
        }
        // Real-world preference domains are opaque IDs, including helper and
        // platform suffixes. None may claim a directory from one component.
        let preferenceDomains = [
            "com.t3tools.t3code", "com.tencent.Lemon", "com.tencent.LemonMonitor",
            "com.tencent.LemonUpdate", "com.tencent.WeWorkMac", "com.tencent.xinWeChat",
            "com.todesktop.230313mzl4w4u92", "com.unity3d.UnityEditor5.x", "com.unity3d.unityhub",
            "com.uranusjr.macdown", "com.wbswitch.app", "com.workbuddy.workbuddy-ai.office",
            "com.workbuddy.workbuddy-ai", "com.xk72.Charles", "com.xk72.charles.config",
            "dev.commandline.waveterm", "dev.zcode.app", "group.com.facebook.family", "io.playcover.PlayCover",
        ]
        for domain in preferenceDomains {
            let pieces = domain.lowercased().split(separator: ".").map(String.init)
            for piece in pieces {
                try fm.createDirectory(at: home.appendingPathComponent(".\(piece)"), withIntermediateDirectories: true)
                try fm.createDirectory(at: home.appendingPathComponent(".config/\(piece)"), withIntermediateDirectories: true)
            }
            precondition(paths(domain, domain).isEmpty, "Bundle components must not become aliases: \(domain)")
            let exact = ".config/\(domain)"
            try fm.createDirectory(at: home.appendingPathComponent(exact), withIntermediateDirectories: true)
            precondition(paths(domain, domain) == [exact], "Only full IDs may match unknown products: \(domain)")
        }
        for domain in ["corespotlightd", "diagnostics_agent", "familycircled", "fyne", "icloudmailagent",
                       "knowledge-agent", "localizationswitcherd", "loginwindow", "mbuseragent",
                       "moppet-context-window-2DF1BCEA-7599-4F66-95DD-4B0F4F29F6B9",
                       "moppet-settings-model-context-2BC0C496-D67B-437B-B5DD-D7B2D3159E80",
                       "com..codearts", "com.example/../../", "com.example.\u{200B}agent", "com.example.agent\n"] {
            precondition(paths("CodeArts", domain).isEmpty, "Invalid or non-app preference IDs must not claim data")
        }
        for name in ["App", "Config", "Cache", "Local", "Share", "State", "SSH", "AWS", "Cargo", "Bun"] {
            precondition(paths(name, "com.example.unknown").isEmpty, "Generic app names must not claim shared roots")
        }
        let target = home.appendingPathComponent("other-product")
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: home.appendingPathComponent(".linkedagent"), withDestinationURL: target)
        precondition(paths("LinkedAgent", "com.example.linked").isEmpty, "Symlinks must not claim another product's data")
        precondition(UninstallHomeData.candidates(appName: "CodeArts", bundleID: "com.codearts.work",
                                                home: home.appendingPathComponent("missing")).isEmpty,
                     "Missing roots must return no candidates")
        print("PASS: CodeArts, bundle-only requests, AI app isolation, XDG, case, names, symlinks and missing roots")

        if let flag = CommandLine.arguments.firstIndex(of: "--check-home"),
           CommandLine.arguments.indices.contains(flag + 1) {
            let realHome = URL(fileURLWithPath: CommandLine.arguments[flag + 1])
            for (name, bundle, directory) in [("CodeArts", "com.codearts.work", ".codearts"),
                                               ("快捷工作", "com.amazon.QuickWork.mac", ".quickwork")] {
                let candidates = UninstallHomeData.candidates(appName: name, bundleID: bundle, home: realHome)
                for candidate in candidates { print("FOUND: \(candidate.path)") }
                if fm.fileExists(atPath: realHome.appendingPathComponent(directory).path) {
                    precondition(candidates.contains { $0.lastPathComponent == directory },
                                 "Installed \(name) directory must be detected")
                }
            }
        }
    }
}
