import Foundation

struct ArchiveCommandResult {
    let status: Int32
    let output: String
    let cancelled: Bool
    let stageStatuses: [Int32]

    init(status: Int32, output: String, cancelled: Bool, stageStatuses: [Int32] = []) {
        self.status = status
        self.output = output
        self.cancelled = cancelled
        self.stageStatuses = stageStatuses.isEmpty ? [status] : stageStatuses
    }

    /// 管道中任意一段失败都算失败（尤其是 .tar.gz 第一段解压流中断）。
    var pipelineFailed: Bool {
        stageStatuses.contains { $0 > 1 }
    }
}

struct ArchiveStage {
    let executable: URL
    let args: [String]
    /// 需要从 stdin 喂给进程的文本（密码 + 换行由调用方补）
    let stdinText: String?
}

enum ArchiveRunner {

    /// 找到随包分发的 7zz。开发时允许从 build/tools 读取。
    static func sevenZipURL() -> URL? {
        var candidates: [URL] = []
        if let override = ProcessInfo.processInfo.environment["CLIPSTATS_7ZZ"], !override.isEmpty {
            candidates.append(URL(fileURLWithPath: override))
        }
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent("7zz"))
        }
        candidates.append(Bundle.main.bundleURL
            .appendingPathComponent("Contents/Resources/7zz"))
        if let executable = Bundle.main.executableURL {
            candidates.append(executable.deletingLastPathComponent()
                .appendingPathComponent("../Resources/7zz"))
        }
        candidates.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/tools/7zz"))
        for candidate in candidates {
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate.standardizedFileURL
            }
        }
        return nil
    }

    static func bsdtarURL() -> URL? {
        for path in ["/usr/bin/bsdtar", "/usr/bin/tar"] {
            if FileManager.default.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }

    static func environment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        // 固定英文输出，错误/进度解析不依赖系统语言。
        env["LANG"] = "en_US.UTF-8"
        env["LC_ALL"] = "en_US.UTF-8"
        env["LANGUAGE"] = "en"
        return env
    }

    /// 同步执行一组管道进程（前一个的 stdout 接后一个的 stdin），返回最后一个进程的结果。
    static func run(_ stages: [ArchiveStage], currentDirectory: URL? = nil) -> ArchiveCommandResult {
        guard !stages.isEmpty else {
            return ArchiveCommandResult(status: -1, output: "内部错误：空的命令", cancelled: false)
        }
        var processes: [Process] = []
        var interPipes: [Pipe] = []
        var previousOutput: Pipe?

        for (index, stage) in stages.enumerated() {
            let process = Process()
            process.executableURL = stage.executable
            process.arguments = stage.args
            process.environment = environment()
            if let currentDirectory {
                process.currentDirectoryURL = currentDirectory
            }
            if let previousOutput {
                process.standardInput = previousOutput
            } else if let text = stage.stdinText {
                let pipe = Pipe()
                process.standardInput = pipe
                if let data = text.data(using: .utf8) {
                    pipe.fileHandleForWriting.write(data)
                }
                try? pipe.fileHandleForWriting.close()
            } else {
                process.standardInput = FileHandle.nullDevice
            }

            if index < stages.count - 1 {
                let output = Pipe()
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                interPipes.append(output)
                previousOutput = output
            }
            processes.append(process)
        }

        guard let last = processes.last else {
            return ArchiveCommandResult(status: -1, output: "内部错误：没有进程", cancelled: false)
        }
        let capture = Pipe()
        last.standardOutput = capture
        last.standardError = capture

        var launchError: String?
        for process in processes {
            do {
                try process.run()
            } catch {
                launchError = error.localizedDescription
                break
            }
        }
        // 子进程已经复制了 FD；立即关闭父进程持有的中间管道与写端，避免上游异常退出时下游永远等不到 EOF。
        for pipe in interPipes {
            try? pipe.fileHandleForWriting.close()
            try? pipe.fileHandleForReading.close()
        }
        previousOutput = nil
        try? capture.fileHandleForWriting.close()

        if let launchError {
            for process in processes where process.isRunning { process.terminate() }
            try? capture.fileHandleForReading.close()
            return ArchiveCommandResult(status: 127, output: "无法启动解压引擎：\(launchError)", cancelled: false)
        }

        let data = capture.fileHandleForReading.readDataToEndOfFile()
        try? capture.fileHandleForReading.close()
        for process in processes { process.waitUntilExit() }
        return ArchiveCommandResult(
            status: last.terminationStatus,
            output: String(decoding: data, as: UTF8.self),
            cancelled: false,
            stageStatuses: processes.map(\.terminationStatus)
        )
    }

    /// 把 7zz 的错误输出压缩成给用户看的短句。
    static func friendlyError(from result: ArchiveCommandResult, operation: String = "解压") -> String {
        if result.output.contains("Cannot open encrypted archive") {
            return "无法打开加密压缩包：密码错误或缺少密码。"
        }
        if result.output.contains("Wrong password") || result.output.contains("Data Error in encrypted file") {
            return "密码错误，请重新输入。"
        }
        if result.output.contains("Unexpected end of archive") {
            return "压缩包不完整：可能缺少分卷，或文件已损坏。"
        }
        if result.output.contains("No space left on device") {
            return "磁盘空间不足，无法\(operation)。"
        }
        if result.output.contains("Permission denied") {
            return "没有权限写入目标文件夹，请在系统设置中授权后重试。"
        }
        if result.output.contains("Can't open as archive") || result.output.contains("Cannot open the file as archive") {
            return "无法识别这个压缩包，文件可能已损坏或格式不受支持。"
        }
        if result.output.contains("Unsupported Method") {
            return "压缩包使用了暂不支持的压缩算法。"
        }
        if result.output.contains("Headers Error") || result.output.contains("CRC Failed") {
            return "压缩包校验失败，文件可能已损坏。"
        }
        let lines = result.output
            .replacingOccurrences(of: "\u{8}", with: "")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .filter { !$0.hasPrefix("7-Zip") && !$0.hasPrefix("64-bit") && !$0.hasPrefix("Scanning") }
        let interesting = lines.filter {
            $0.contains("ERROR") || $0.contains("Error") || $0.contains("Cannot") || $0.contains("Can't")
                || $0.contains("failed") || $0.contains("Failed") || $0.contains("Unsupported")
        }
        let chosen = interesting.isEmpty ? Array(lines.suffix(3)) : Array(interesting.suffix(4))
        return chosen.isEmpty ? "\(operation)失败（退出码 \(result.status)）。" : chosen.joined(separator: "\n")
    }
}
