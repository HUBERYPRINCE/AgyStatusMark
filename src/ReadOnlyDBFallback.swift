import Foundation
import SQLite3

/// Read-only fallback reader for `~/.gemini/antigravity/conversation_summaries.db`.
/// Used automatically when the HUD runs standalone or before the Sidecar HTTP bridge responds,
/// and never writes to or locks the database (`SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX`).
enum ReadOnlySummariesReader {
  static func defaultDBPath() -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return "\(home)/.gemini/antigravity/conversation_summaries.db"
  }

  static func fetchRecentTopLevelConversations(limit: Int = 40) -> [LiveConversationDTO] {
    let dbPath = defaultDBPath()
    guard FileManager.default.fileExists(atPath: dbPath) else { return [] }

    var db: OpaquePointer?
    let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
    guard sqlite3_open_v2(dbPath, &db, flags, nil) == SQLITE_OK, let handle = db else {
      if let db = db { sqlite3_close(db) }
      return []
    }
    defer { sqlite3_close(handle) }
    sqlite3_busy_timeout(handle, 120)

    let sql = """
      SELECT conversation_id, title, preview, workspace_uris, project_id, status, last_modified_time
      FROM conversation_summaries
      WHERE parent_conversation_id = '' AND nesting_depth = 0 AND killed = 0
      ORDER BY last_modified_time DESC
      LIMIT ?;
    """

    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else {
      return []
    }
    defer { sqlite3_finalize(s) }
    sqlite3_bind_int(s, 1, Int32(limit))

    var results: [LiveConversationDTO] = []
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let isoNoFrac = ISO8601DateFormatter()
    isoNoFrac.formatOptions = [.withInternetDateTime]

    while sqlite3_step(s) == SQLITE_ROW {
      let id = colString(s, 0)
      if id.isEmpty { continue }
      let rawTitle = colString(s, 1)
      let preview = colString(s, 2)
      let wsJson = colString(s, 3)
      let projectId = colString(s, 4)
      let status = colString(s, 5)
      let modStr = colString(s, 6)

      let displayTitle = !rawTitle.isEmpty ? rawTitle : cleanSummaryFallback(preview)
      let projectName = extractProjectName(workspaceUrisJSON: wsJson, projectId: projectId)
      let runState: String
      if status.contains("RUNNING") {
        runState = "RUN_STATE_RUNNING"
      } else if status.contains("CANCEL") {
        runState = "RUN_STATE_CANCELLING"
      } else {
        runState = "RUN_STATE_IDLE"
      }

      let modDate = iso.date(from: modStr) ?? isoNoFrac.date(from: modStr) ?? Date()
      let ms = modDate.timeIntervalSince1970 * 1000.0

      results.append(
        LiveConversationDTO(
          id: id,
          title: displayTitle,
          projectName: projectName,
          projectId: projectId,
          runState: runState,
          createTimeMs: ms,
          updateTimeMs: ms,
          isCurrentInSidecar: nil
        )
      )
    }

    return results
  }

  private static func colString(_ stmt: OpaquePointer, _ idx: Int32) -> String {
    guard let ptr = sqlite3_column_text(stmt, idx) else { return "" }
    return String(cString: ptr)
  }

  private static func cleanSummaryFallback(_ raw: String) -> String {
    let trimmed = raw
      .replacingOccurrences(of: "\n", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return "新对话" }
    if trimmed.count <= 36 { return trimmed }
    return String(trimmed.prefix(35)) + "…"
  }

  static func extractProjectName(workspaceUrisJSON: String, projectId: String) -> String {
    if !workspaceUrisJSON.isEmpty,
       let data = workspaceUrisJSON.data(using: .utf8),
       let arr = try? JSONSerialization.jsonObject(with: data) as? [String],
       let first = arr.first,
       !first.isEmpty {
      if let url = URL(string: first) {
        let name = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        if !name.isEmpty && name != "/" {
          return name
        }
      }
      let rawLast = (first as NSString).lastPathComponent
      let decoded = rawLast.removingPercentEncoding ?? rawLast
      if !decoded.isEmpty { return decoded }
    }
    if projectId == "default-cli-project" { return "CLI" }
    return "Global"
  }
}
