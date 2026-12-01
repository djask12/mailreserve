// FolderSurvey.swift — counts how many messages the server shows in every folder, without
// downloading anything. This is how you check that a provider exposes all your mail (Yahoo's
// regular server shows at most 10,000 per folder; its export server about 100,000).

public struct FolderSurveyLine: Equatable, Sendable {
    public var folder: String
    public var exists: Int?
    public var error: String?

    /// What deserves a closer look, or nil when the count looks fine.
    public var concern: String? {
        guard let exists else { return "couldn't open: \(error ?? "unknown error")" }
        if exists == 10_000 { return "exactly 10,000: the server may be hiding older mail" }
        if exists >= 100_000 { return "100,000 or more: Yahoo says folders this big may not download fully; split it" }
        return nil
    }
}

public enum FolderSurvey {
    /// EXAMINEs every selectable folder. A folder that fails is recorded; throttling stops the survey.
    public static func run(session: any IMAPSession) async throws -> [FolderSurveyLine] {
        var lines: [FolderSurveyLine] = []
        for folder in try await session.listFolders() where folder.isSelectable {
            do {
                let status = try await session.examine(folder)
                lines.append(FolderSurveyLine(folder: folder.name, exists: status.exists))
            } catch IMAPError.commandFailed(_, let response) {
                lines.append(FolderSurveyLine(folder: folder.name, exists: nil, error: response))
            }
        }
        return lines
    }
}
