import Foundation
import Combine
import CryptoKit

struct HFModelInfo: Decodable {
    let sha: String
    let siblings: [HFModelFile]
}
struct HFModelFile: Decodable {
    struct LFS: Decodable { let sha256: String; let size: Int64 }
    let rfilename: String
    let size: Int64?
    let lfs: LFS?
}
struct SavedModel: Codable {
    let repo: String
    let revision: String
    let weightFile: String
}
struct DownloadedModel: Identifiable {
    let record: SavedModel
    let directory: URL
    var id: String { directory.path }
}
struct ModelDownloadError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum ModelDownloadRules {
    static func validateRepo(_ input: String) throws -> String {
        let repo = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard repo.range(of: #"^[A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9][A-Za-z0-9_.-]*$"#, options: .regularExpression) != nil,
              !repo.contains(".."), !repo.contains("--"), repo.count <= 192 else {
            throw ModelDownloadError(message: "请输入 owner/model 格式的 Hugging Face 模型名，不是网址或本地路径。")
        }
        return repo
    }
    static func validateConfig(_ data: Data) throws {
        guard let config = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ModelDownloadError(message: "模型 config.json 无效。") }
        let dimensions = ["n_mels", "n_audio_ctx", "n_audio_state", "n_audio_head", "n_audio_layer", "n_vocab", "n_text_ctx", "n_text_state", "n_text_head", "n_text_layer"]
        guard dimensions.allSatisfy({ (config[$0] as? Int ?? 0) > 0 }),
              Set(config.keys).isSubset(of: Set(dimensions + ["model_type", "quantization"])),
              config["model_type"] == nil || config["model_type"] as? String == "whisper" else {
            throw ModelDownloadError(message: "该仓库不是兼容的 MLX Whisper 模型；不支持 Transformers、GGUF 或其他语音模型格式。")
        }
    }
    static func verifyWeight(_ file: URL, expected: HFModelFile) throws {
        let size = (try file.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
        guard size > 0 else { throw ModelDownloadError(message: "权重文件为空。") }
        if let expectedSize = expected.lfs?.size ?? expected.size, Int64(size) != expectedSize {
            throw ModelDownloadError(message: "权重文件长度不符，请重试下载。")
        }
        if let checksum = expected.lfs?.sha256 {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var hash = SHA256()
            while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty { hash.update(data: data) }
            let actual = hash.finalize().map { String(format: "%02x", $0) }.joined()
            guard actual == checksum.lowercased() else { throw ModelDownloadError(message: "权重 SHA-256 校验失败，请重试下载。") }
        }
    }
}

private final class ModelTransferProgress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let update: @Sendable (Int64, Int64) -> Void
    init(update: @escaping @Sendable (Int64, Int64) -> Void) { self.update = update }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        update(totalBytesWritten, totalBytesExpectedToWrite)
    }
}

@MainActor final class ModelDownloads: ObservableObject {
    @Published var repo = ""
    @Published var downloading = false
    @Published var progress: Double = 0
    @Published var status = "输入公开 MLX Whisper 仓库名，下载后自动选用。"
    @Published var models: [DownloadedModel] = []
    private var task: Task<Void, Never>?
    private let root: URL
    private let session: URLSession
    private var generation = UUID()

    init(root: URL? = nil) {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Cue Watch/Models", isDirectory: true)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 3600
        session = URLSession(configuration: config)
        refresh()
    }
    func refresh() {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        models = dirs.compactMap { dir in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("cue-model.json")),
                  let record = try? JSONDecoder().decode(SavedModel.self, from: data),
                  ["weights.npz", "weights.safetensors"].contains(record.weightFile),
                  FileManager.default.fileExists(atPath: dir.appendingPathComponent(record.weightFile).path),
                  let config = try? Data(contentsOf: dir.appendingPathComponent("config.json")),
                  (try? ModelDownloadRules.validateConfig(config)) != nil else { return nil }
            return DownloadedModel(record: record, directory: dir)
        }.sorted { $0.record.repo < $1.record.repo }
    }
    func cancel() { status = "正在取消下载…"; task?.cancel() }
    func start(onReady: @escaping (URL) -> Void) {
        guard !downloading else { return }
        let name: String
        do { name = try ModelDownloadRules.validateRepo(repo) }
        catch { status = error.localizedDescription; return }
        downloading = true; progress = 0; status = "正在检查仓库与模型格式…"
        let token = UUID(); generation = token
        task = Task {
            defer { downloading = false; task = nil }
            do {
                let directory = try await download(name, token: token)
                try Task.checkCancellation()
                refresh(); status = "下载完成，已选用 \(name)"; progress = 1
                onReady(directory)
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled { status = "下载已取消；已有模型不受影响。" }
                else { status = "下载失败：\(error.localizedDescription)" }
            }
        }
    }
    private func checkResponse(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw ModelDownloadError(message: "下载服务器响应无效。") }
        switch http.statusCode {
        case 200...299: return
        case 401,403: throw ModelDownloadError(message: "仓库需要登录或授权；目前仅支持无需登录的公开模型。")
        case 404: throw ModelDownloadError(message: "找不到模型仓库或所需文件，请核对模型名。")
        default: throw ModelDownloadError(message: "Hugging Face 返回 HTTP \(http.statusCode)，请稍后重试。")
        }
    }
    private func download(_ name: String, token: UUID) async throws -> URL {
        let (metadata, response) = try await session.data(from: URL(string: "https://huggingface.co/api/models/\(name)?blobs=true")!)
        try checkResponse(response)
        let info = try JSONDecoder().decode(HFModelInfo.self, from: metadata)
        guard info.sha.range(of: "^[a-fA-F0-9]{40}$", options: .regularExpression) != nil else { throw ModelDownloadError(message: "模型版本信息无效。") }
        guard info.siblings.contains(where: { $0.rfilename == "config.json" }),
              let weight = info.siblings.first(where: { $0.rfilename == "weights.safetensors" }) ?? info.siblings.first(where: { $0.rfilename == "weights.npz" }) else {
            throw ModelDownloadError(message: "仓库缺少 MLX Whisper 的 config.json 或 weights.npz / weights.safetensors。")
        }
        // Pin every file to the same commit even if the repository changes mid-download.
        let base = "https://huggingface.co/\(name)/resolve/\(info.sha)/"
        let (config, configResponse) = try await session.data(from: URL(string: base + "config.json")!)
        try checkResponse(configResponse); try ModelDownloadRules.validateConfig(config)
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let destination = root.appendingPathComponent(name.replacingOccurrences(of: "/", with: "--") + "--" + info.sha)
        if models.contains(where: { $0.directory.standardizedFileURL.path == destination.standardizedFileURL.path }) { return destination }
        // Unfinished downloads never enter the model list or replace an existing version.
        let staging = root.appendingPathComponent(".partial-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        try config.write(to: staging.appendingPathComponent("config.json"))
        status = "正在下载权重…"
        let expectedSize = weight.lfs?.size ?? weight.size ?? 0
        let delegate = ModelTransferProgress { [weak self] written, expected in
            Task { @MainActor in
                guard let self, self.downloading, self.generation == token, !Task.isCancelled else { return }
                let total = expected > 0 ? expected : expectedSize
                self.progress = total > 0 ? min(0.99, Double(written) / Double(total)) : 0
                self.status = "正在下载：\(ByteCountFormatter.string(fromByteCount: written, countStyle: .file)) / \(total > 0 ? ByteCountFormatter.string(fromByteCount: total, countStyle: .file) : "未知大小")"
            }
        }
        let (temporary, weightResponse) = try await session.download(from: URL(string: base + weight.rfilename)!, delegate: delegate)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try checkResponse(weightResponse); try Task.checkCancellation()
        let localWeight = staging.appendingPathComponent(weight.rfilename)
        try FileManager.default.moveItem(at: temporary, to: localWeight)
        status = "正在校验权重完整性…"
        try await Task.detached { try ModelDownloadRules.verifyWeight(localWeight, expected: weight) }.value
        try Task.checkCancellation()
        let record = SavedModel(repo: name, revision: info.sha, weightFile: weight.rfilename)
        try JSONEncoder().encode(record).write(to: staging.appendingPathComponent("cue-model.json"))
        try FileManager.default.moveItem(at: staging, to: destination)
        return destination
    }
}
