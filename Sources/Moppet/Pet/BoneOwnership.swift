import Foundation
import VRMKit

/// Which system writes a node's **rotation** every frame.
///
/// The renderer runs procedural poses first and then `VRMEntity.update(deltaTime:)`,
/// which solves spring bones. A node listed in both sets is written twice per
/// frame, and the later writer silently wins — the exact failure the bundled
/// asset used to hit with its wing bones. Rotation is the owned channel here:
/// chibi only writes `scale`, which spring bones preserve.
public enum BoneOwnership: Equatable, Sendable {
    /// Written by this engine (procedural pose, wing fold, …).
    case procedural(owner: String)
    /// Written by VRMKit's `SpringBoneRig`.
    case springBone(group: String)
    /// Written by the humanoid skeleton (procedural pose or a baked VRMA clip).
    case skeletal

    public var isProcedural: Bool {
        if case .procedural = self { return true }
        return false
    }
}

/// Reads the spring groups out of the VRM extension JSON and reports nodes that
/// a spring and a procedural writer both rotate.
///
/// The public `VRMEntity` API does not expose the spring rig's node table, so the
/// groups are read from the same document VRMKit itself consumes:
/// - VRM 0.x: `extensions.VRM.secondaryAnimation.boneGroups`
/// - VRM 1.0: `extensions.VRMC_springBone.springs`
///
/// VRM 0.x lists only each chain's root; the rig swings every descendant, so the
/// subtree is expanded through `gltf.nodes[].children`. VRM 1.0 lists explicit
/// joints and writes only those.
public enum BoneOwnershipAudit {

    public struct SpringGroup: Equatable, Sendable {
        public let name: String
        public let nodeNames: [String]

        public init(name: String, nodeNames: [String]) {
            self.name = name
            self.nodeNames = nodeNames
        }
    }

    /// Same audit from a file on disk, for smoke tests that must read the
    /// shipped asset rather than a fixture.
    public static func springGroups(at url: URL) throws -> [SpringGroup] {
        try springGroups(in: VRM(withURL: url))
    }

    /// Spring-owned node names, grouped the way the asset groups them.
    public static func springGroups(in vrm: VRM) -> [SpringGroup] {
        let document = vrm.document
        let nodes = document.gltf.nodes

        func name(of index: Int?) -> String? {
            guard let index, nodes.indices.contains(index) else { return nil }
            return nodes[index].name
        }

        switch vrm {
        case .v0:
            let groups = document.gltf.extensions?
                .objectValue?["VRM"]?
                .objectValue?["secondaryAnimation"]?
                .objectValue?["boneGroups"]?
                .arrayValue ?? []
            return groups.enumerated().map { index, group in
                let object = group.objectValue ?? [:]
                let roots = (object["bones"]?.arrayValue ?? []).compactMap(\.indexValue)
                let all = roots.flatMap { subtree(of: $0, in: nodes) }
                return SpringGroup(
                    name: object["comment"]?.stringValue ?? "group\(index)",
                    nodeNames: all.compactMap { name(of: $0) })
            }

        case .v1:
            let springs = document.gltf.extensions?
                .objectValue?["VRMC_springBone"]?
                .objectValue?["springs"]?
                .arrayValue ?? []
            return springs.enumerated().map { index, spring in
                let object = spring.objectValue ?? [:]
                let joints = (object["joints"]?.arrayValue ?? [])
                    .compactMap { $0.objectValue?["node"]?.indexValue }
                return SpringGroup(
                    name: object["name"]?.stringValue ?? "spring\(index)",
                    nodeNames: joints.compactMap { name(of: $0) })
            }
        }
    }

    /// Names that both a spring group and a procedural owner write.
    ///
    /// Output is sorted so a debug assertion and a smoke check read the same.
    public static func overlaps(springGroups: [SpringGroup],
                                procedural: [String: BoneOwnership]) -> [String] {
        let proceduralNames = Set(procedural.compactMap { name, ownership in
            ownership.isProcedural ? name : nil
        })
        let springNames = Set(springGroups.flatMap(\.nodeNames))
        return proceduralNames.intersection(springNames).sorted()
    }

    /// Names a procedural writer may keep when a spring owns the node.
    ///
    /// This is the release-build degradation: the later spring solve wins
    /// anyway, so writing the procedural pose first only adds jitter.
    public static func nonConflicting(proceduralNames: [String],
                                      conflicts: [String]) -> [String] {
        let conflictSet = Set(conflicts)
        return proceduralNames.filter { !conflictSet.contains($0) }
    }

    /// A glTF node and every descendant, breadth first. Order is irrelevant to
    /// the audit; duplicates are removed by the caller's set.
    private static func subtree(of index: Int, in nodes: [GLTF.Node]) -> [Int] {
        guard nodes.indices.contains(index) else { return [] }
        var result: [Int] = []
        var queue = [index]
        var seen: Set<Int> = []
        while let current = queue.popLast() {
            guard !seen.contains(current), nodes.indices.contains(current) else { continue }
            seen.insert(current)
            result.append(current)
            queue.append(contentsOf: nodes[current].children ?? [])
        }
        return result
    }
}
