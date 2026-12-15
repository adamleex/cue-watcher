import Foundation
import CryptoKit

@main struct DownloadTest {
    @MainActor static func main() async throws {
        func expect(_ ok: Bool, _ message: String) { if !ok { fatalError(message) } }
        for repo in ["../bad", "https://huggingface.co/a/b", "a/b/c", "a/../x"] {
            expect((try? ModelDownloadRules.validateRepo(repo)) == nil, "Invalid repo accepted")
        }
        expect(try ModelDownloadRules.validateRepo(" mlx-community/whisper-tiny-mlx ") == "mlx-community/whisper-tiny-mlx", "Valid repo rejected")
        expect((try? ModelDownloadRules.validateConfig(Data("{\"model_type\":\"bert\"}".utf8))) == nil, "Wrong architecture accepted")
        let data = Data("valid weights test".utf8)
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: temporary)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let good = HFModelFile(rfilename: "weights.npz", size: Int64(data.count), lfs: .init(sha256: digest, size: Int64(data.count)))
        try ModelDownloadRules.verifyWeight(temporary, expected: good)
        let bad = HFModelFile(rfilename: "weights.npz", size: Int64(data.count), lfs: .init(sha256: String(repeating: "0", count: 64), size: Int64(data.count)))
        expect((try? ModelDownloadRules.verifyWeight(temporary, expected: bad)) == nil, "Corrupt checksum accepted")
        print("PASS: repo/config validation and checksum verification")
        guard CommandLine.arguments.count > 1 else { return }
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let manager = ModelDownloads(root: root)
        manager.repo = "mlx-community/whisper-tiny-mlx"
        var result: URL?
        manager.start { result = $0 }
        var elapsed = 0
        while manager.downloading && elapsed < 900 {
            try await Task.sleep(nanoseconds: 1_000_000_000); elapsed += 1
            if elapsed % 10 == 0 { print(manager.status) }
        }
        guard let result else { manager.cancel(); fatalError(manager.status) }
        expect(manager.models.contains(where: { $0.directory.standardizedFileURL.path == result.standardizedFileURL.path }), "Downloaded model not listed")
        let reopened = ModelDownloads(root: root)
        expect(reopened.models.count == manager.models.count, "Models did not survive restart")
        print("PASS: real HF download, SHA256, model list persistence: \(result.path)")
        manager.start { _ in }
        while manager.downloading { try await Task.sleep(nanoseconds: 200_000_000) }
        expect(manager.status.hasPrefix("下载完成"), "Cached model failed")
        print("PASS: repeat selection reuses existing completed model")
        let previousCount = manager.models.count
        manager.repo = "openai/whisper-tiny"
        var unexpectedReady = false
        manager.start { _ in unexpectedReady = true }
        while manager.downloading { try await Task.sleep(nanoseconds: 200_000_000) }
        expect(!unexpectedReady && manager.status.hasPrefix("下载失败"), "Incompatible repository was accepted")
        expect(manager.models.count == previousCount, "Failed download changed installed models")
        manager.repo = "mlx-community/whisper-small-mlx"
        manager.start { _ in unexpectedReady = true }
        manager.cancel()
        while manager.downloading { try await Task.sleep(nanoseconds: 200_000_000) }
        expect(!unexpectedReady && manager.status.contains("已取消"), "Cancellation failed")
        expect(manager.models.count == previousCount, "Cancellation changed installed models")
        print("PASS: incompatible repository rejected; cancellation preserves installed models")
    }
}
