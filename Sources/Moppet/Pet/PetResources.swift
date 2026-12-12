import Foundation

/// Locates files inside MatePet's SwiftPM resource bundle.
///
/// `resources: [.copy("Resources")]` copies the folder verbatim, and on the
/// current toolchain `Bundle.module.resourceURL` already points at that
/// `…/Moppet_Pet.bundle/Resources` directory. Appending another
/// `Resources/` produced `Resources/Resources/Zome.vrm`, which is why the
/// native renderer failed with "The file “Zome.vrm” couldn't be opened
/// because there is no such file."
///
/// Resolve through `Bundle.url(forResource:…)` first (it searches
/// `resourceURL`), then fall back to the explicit bundle layouts so the code
/// keeps working if a future toolchain exposes the bundle root instead.
enum MatePetResources {
    /// Directory the loopback asset server serves from — the one that
    /// actually contains `mate-pet.html`.
    static var webRoot: URL? {
        candidates.first {
            FileManager.default.fileExists(
                atPath: $0.appendingPathComponent("mate-pet.html").path)
        }
    }

    static func url(_ name: String,
                    withExtension ext: String,
                    subdirectory: String? = nil) -> URL? {
        if let url = Bundle.module.url(forResource: name,
                                       withExtension: ext,
                                       subdirectory: subdirectory) {
            return url
        }
        for base in candidates {
            for prefix in ["", "Resources/"] {
                let dir = prefix + (subdirectory.map { $0 + "/" } ?? "")
                let candidate = base.appendingPathComponent(dir + "\(name).\(ext)")
                if FileManager.default.fileExists(atPath: candidate.path) {
                    return candidate
                }
            }
        }
        return nil
    }

    private static var candidates: [URL] {
        var urls: [URL] = []
        if let resource = Bundle.module.resourceURL {
            urls.append(resource)
            // `.copy("Resources")` puts the web root one level below the
            // bundle's resource URL (…/Contents/Resources/Resources).
            urls.append(resource.appendingPathComponent("Resources", isDirectory: true))
        }
        urls.append(Bundle.module.bundleURL)
        urls.append(Bundle.module.bundleURL
            .appendingPathComponent("Resources", isDirectory: true))
        return urls
    }
}
