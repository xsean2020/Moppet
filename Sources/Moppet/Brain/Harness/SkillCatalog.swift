import Foundation

/// A reusable workflow, loaded on demand — the harness component with the best
/// cost/benefit ratio (design doc §5.4). Only `name` + `description` are
/// always visible; the body costs nothing until `use_skill` reads it.
struct Skill: Equatable {
    var name: String
    var description: String
    var body: String
    var path: String { "\(HarnessSurface.skillDir)/\(name)/SKILL.md" }
}

enum SkillCatalog {

    /// The user's own skills (助手 → 能力 → Skills, `skills.json`) belong to the
    /// same on-demand catalog. The chat picker injects one skill's instructions
    /// for a single turn, but "用我的 X 技能" needs X to be *advertised* and
    /// *loadable by name* — advertising only the harness's five built-ins made
    /// every user skill invisible to `use_skill`, so the request quietly became
    /// an ordinary answer.
    private struct UserSkillRecord: Decodable {
        let id: String
        let name: String
        let description: String?
        let instructions: String
        let enabled: Bool
        let scope: String
    }

    /// Enabled, chat-scope user skills. Workspace-only entries are filtered out:
    /// the catalog is read by the Chat lane, where they are out of scope.
    static func userSkills() -> [Skill] {
        guard let data = try? Data(contentsOf: SkillsStore.storeFile),
              let decoded = try? JSONDecoder().decode([UserSkillRecord].self, from: data)
        else { return [] }
        return decoded.compactMap { record in
            let body = record.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
            guard record.enabled, record.scope != "workspace",
                  !body.isEmpty, HarnessSurface.isValidName(record.id) else { return nil }
            let description = (record.description ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return Skill(name: record.id,
                         description: description.isEmpty ? record.name : description,
                         body: body)
        }
    }

    static func skills(tree: HarnessSurface.Tree? = nil) -> [Skill] {
        let loaded = tree ?? HarnessStore.load()
        var out: [Skill] = HarnessSurface.skillNames(in: loaded).compactMap { name -> Skill? in
            guard let text = loaded["\(HarnessSurface.skillDir)/\(name)/SKILL.md"] else { return nil }
            return parse(name: name, text: text)
        }
        // Curated harness skills win a name clash — a user skill may not shadow
        // the safety-relevant ones.
        let taken = Set(out.map(\.name))
        out.append(contentsOf: userSkills().filter { !taken.contains($0.name) })
        return out
    }

    static func parse(name: String, text: String) -> Skill? {
        let parsed = Frontmatter.parse(text)
        let description = parsed.fields["description"]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !description.isEmpty, !parsed.body.isEmpty else { return nil }
        // `name:` is optional but overrides the directory at load time; a
        // mismatch silently breaks every trigger line, so trust the directory.
        return Skill(name: name, description: description, body: parsed.body)
    }

    /// The always-on advertisement: one line per skill, rendered into
    /// `tool_guidance.md`'s `{{skills}}` placeholder at compose time, so the
    /// list can never go stale (design doc §5.4).
    static func advertisement(tree: HarnessSurface.Tree) -> String {
        let all = skills(tree: tree)
        guard !all.isEmpty else { return "（暂无技能。）" }
        return all
            .map { "- \($0.name): \($0.description)" }
            .joined(separator: "\n")
    }

    /// `use_skill` backend. Returns the body, or an actionable error.
    static func load(name: String) -> String {
        guard let skill = skills().first(where: { $0.name == name }) else {
            let available = skills().map(\.name).joined(separator: ", ")
            return "error: no skill named '\(name)'. Available: \(available.isEmpty ? "(none)" : available)"
        }
        return "# \(skill.name)\n\n\(skill.body)"
    }

    /// Install or replace a skill. Human- or evolver-authored; the caller is
    /// responsible for validation before this is allowed to land in `active/`.
    @discardableResult
    static func install(_ skill: Skill) -> Bool {
        guard HarnessSurface.isValidName(skill.name),
              !skill.description.trimmingCharacters(in: .whitespaces).isEmpty,
              !skill.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        let text = Frontmatter.render(fields: [
            ("name", skill.name),
            ("description", skill.description),
        ], body: skill.body)
        return HarnessStore.writeFile(skill.path, text)
    }

    static func remove(name: String) -> Bool {
        HarnessStore.deleteFile("\(HarnessSurface.skillDir)/\(name)/SKILL.md")
    }
}
