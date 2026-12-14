import Foundation
import Darwin

/// 把压缩包的 quarantine 扩展到解压出来的文件。
/// 不传播的话，从网上下载的压缩包里若含 .app / 脚本，可能绕过 Gatekeeper 检查。
enum ArchiveQuarantine {
    private static let attribute = "com.apple.quarantine"

    static func value(of path: String) -> Data? {
        let size = getxattr(path, attribute, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes {
            getxattr(path, attribute, $0.baseAddress, size, 0, XATTR_NOFOLLOW)
        }
        guard read > 0 else { return nil }
        return data.prefix(read)
    }

    static func apply(_ value: Data, to url: URL) {
        apply(value, path: url.path)
    }

    private static func apply(_ value: Data, path: String) {
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        _ = value.withUnsafeBytes {
            setxattr(path, attribute, $0.baseAddress, value.count, 0, XATTR_NOFOLLOW)
        }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { return }
        guard let children = try? FileManager.default.contentsOfDirectory(atPath: path) else { return }
        for child in children {
            apply(value, path: (path as NSString).appendingPathComponent(child))
        }
    }
}
