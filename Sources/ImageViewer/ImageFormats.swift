import Foundation

/// 受支持的图片格式识别与同目录邻近图片扫描。
///
/// 该文件同时被主 App 与访达扩展编译，只依赖 Foundation。
enum ImageFormats {

    static let rasterExtensions: Set<String> = [
        "jpg", "jpeg", "jpe", "jfif",
        "png", "apng",
        "heic", "heif", "hif",
        "webp",
        "gif",
        "tif", "tiff",
        "bmp", "dib",
        "avif",
        "ico", "icns",
        "psd",
        "exr",
        "jp2", "j2k", "jpx",
        "tga",
        "ppm", "pgm", "pbm",
    ]

    static let svgExtensions: Set<String> = [
        "svg", "svgz",
    ]

    static let rawExtensions: Set<String> = [
        "dng", "cr2", "cr3", "nef", "nrw", "arw", "srf", "sr2",
        "raf", "orf", "rw2", "pef", "srw", "rwl", "3fr", "iiq",
    ]

    static let allExtensions: Set<String> = rasterExtensions
        .union(svgExtensions)
        .union(rawExtensions)

    static func isSupported(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty else { return false }
        return allExtensions.contains(ext)
    }

    static func isSupported(path: String) -> Bool {
        isSupported(URL(fileURLWithPath: path))
    }

    static func isSVG(_ url: URL) -> Bool {
        svgExtensions.contains(url.pathExtension.lowercased())
    }

    static func isRAW(_ url: URL) -> Bool {
        rawExtensions.contains(url.pathExtension.lowercased())
    }

    /// 扫描同一目录下的所有受支持图片，按与访达一致的自然顺序排序。
    static func neighborImages(around url: URL) -> [URL] {
        let directory = url.deletingLastPathComponent()
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isHiddenKey],
            options: [.skipsHiddenFiles]
        ) else {
            return [url]
        }

        var result = children.filter { item in
            guard isSupported(item) else { return false }
            let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            return !isDir
        }

        let targetPath = url.standardizedFileURL.path
        if !result.contains(where: { $0.standardizedFileURL.path == targetPath }) {
            result.append(url)
        }

        result.sort {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        return result
    }
}
