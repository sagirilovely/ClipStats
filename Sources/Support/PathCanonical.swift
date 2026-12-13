import Foundation
import Darwin

/// 把路径解析成真实路径（含符号链接 / firmlink）。
///
/// Foundation 的 `resolvingSymlinksInPath()` 在 macOS 上不会解析 `/tmp` 这类顶层符号链接，
/// 而 `FileManager.enumerator` 返回的路径又是 `/private/tmp` 形式；两者混用会让相对路径计算错位，
/// 把子目录里的歌全部算成「根目录」。这里直接用 POSIX `realpath`，保证设置里存的根目录
/// 与枚举出来的文件路径口径一致。
enum PathCanonical {
    static func resolve(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let resolved = realpath(trimmed, nil) {
            defer { free(resolved) }
            return String(cString: resolved)
        }
        // 目录暂时不存在（移动硬盘未挂载等）时至少做一次标准化，保留用户选择
        return URL(fileURLWithPath: trimmed).standardizedFileURL.path
    }
}
