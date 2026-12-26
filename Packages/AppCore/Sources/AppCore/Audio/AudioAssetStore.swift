import Foundation

public actor AudioAssetStore {
    public struct Entry: Codable, Equatable, Sendable {
        public let id: String
        public let fileName: String
        public let size: Int
        public var lastAccess: Date

        public init(id: String, fileName: String, size: Int, lastAccess: Date) {
            self.id = id
            self.fileName = fileName
            self.size = size
            self.lastAccess = lastAccess
        }
    }

    public static let shared = AudioAssetStore()

    private let maxBytes: Int = 200 * 1024 * 1024
    private let directoryURL: URL
    private let manifestURL: URL
    private var entries: [String: Entry] = [:]
    private var totalBytes: Int = 0
    private var didBootstrap = false
    /// lastAccess 防抖落盘间隔：内存已更新，磁盘版本稍滞后不影响正确性
    private let manifestPersistInterval: TimeInterval = 60
    private var lastManifestPersist: Date = .distantPast
    /// save 新增条目的 manifest 合并落盘延迟：每轮对话 2 次 save 不再各自全量重写 manifest；
    /// 落盘前被杀进程丢的只是索引，load 会按磁盘文件兜底认领
    private let manifestSaveCoalesceInterval: TimeInterval = 2
    private var pendingManifestPersistTask: Task<Void, Never>?

    public init() {
        let fm = FileManager.default
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask).first!
        directoryURL = base.appendingPathComponent("realtime_audio_cache", isDirectory: true)
        manifestURL = directoryURL.appendingPathComponent("manifest.json", isDirectory: false)

        try? fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        Task { await bootstrap() }
    }

    public func save(_ data: Data) async -> String? {
        let id = UUID().uuidString
        return await save(data, id: id)
    }

    public func save(_ data: Data, id: String) async -> String? {
        await bootstrapIfNeeded()
        let fileName = "\(id).pcm16"
        let fileURL = directoryURL.appendingPathComponent(fileName, isDirectory: false)

        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            return nil
        }

        let entry = Entry(id: id, fileName: fileName, size: data.count, lastAccess: Date())
        if let previous = entries[id] {
            totalBytes -= previous.size
        }
        entries[id] = entry
        totalBytes += data.count
        scheduleManifestPersist()
        await trimIfNeeded()
        return id
    }

    public func load(_ id: String) async -> Data? {
        await bootstrapIfNeeded()
        guard var entry = entries[id] ?? adoptFileOnDisk(id: id) else { return nil }
        let fileURL = directoryURL.appendingPathComponent(entry.fileName, isDirectory: false)
        guard let data = try? Data(contentsOf: fileURL) else {
            entries.removeValue(forKey: id)
            persistManifest()
            return nil
        }

        entry.lastAccess = Date()
        entries[id] = entry
        persistManifestIfStale()
        return data
    }

    public func touch(_ id: String) async {
        await bootstrapIfNeeded()
        guard var entry = entries[id] else { return }
        entry.lastAccess = Date()
        entries[id] = entry
        persistManifestIfStale()
    }

    /// 幂等：init 里的 bootstrap Task 不被等待，任何读写入口都先确保已从磁盘载入，
    /// 否则首个 save 会用只含新条目的 entries 覆盖磁盘 manifest
    private func bootstrapIfNeeded() async {
        guard !didBootstrap else { return }
        await bootstrap()
    }

    private func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        guard let data = try? Data(contentsOf: manifestURL) else { return }
        guard let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else { return }
        // 合并而非覆盖：防御 bootstrap 前已有条目写入内存
        entries = decoded.merging(entries) { _, inMemory in inMemory }
        totalBytes = entries.values.reduce(into: 0) { $0 += $1.size }
        await trimIfNeeded()
    }

    /// manifest 缺条目（合并落盘前进程被杀）但文件仍在时，按磁盘文件认领
    private func adoptFileOnDisk(id: String) -> Entry? {
        let fileName = "\(id).pcm16"
        let fileURL = directoryURL.appendingPathComponent(fileName, isDirectory: false)
        guard let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey]),
              let size = values.fileSize else {
            return nil
        }
        let entry = Entry(id: id, fileName: fileName, size: size, lastAccess: Date())
        entries[id] = entry
        totalBytes += size
        scheduleManifestPersist()
        return entry
    }

    private func persistManifest() {
        pendingManifestPersistTask?.cancel()
        pendingManifestPersistTask = nil
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: manifestURL, options: .atomic)
        lastManifestPersist = Date()
    }

    /// 新增条目合并落盘：窗口内多次 save 只重写一次 manifest
    private func scheduleManifestPersist() {
        guard pendingManifestPersistTask == nil else { return }
        let delay = manifestSaveCoalesceInterval
        pendingManifestPersistTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.flushScheduledManifestPersist()
        }
    }

    private func flushScheduledManifestPersist() {
        guard pendingManifestPersistTask != nil else { return }
        persistManifest()
    }

    /// lastAccess 变化走防抖：条目集合的结构性变更（save/trim/clear 等）始终立即落盘，
    /// 磁盘上滞后的 lastAccess 只影响 LRU 淘汰排序的精度
    private func persistManifestIfStale() {
        guard Date().timeIntervalSince(lastManifestPersist) >= manifestPersistInterval else { return }
        persistManifest()
    }

    private func trimIfNeeded() async {
        guard totalBytes > maxBytes else { return }

        let fm = FileManager.default
        let sorted = entries.values.sorted { $0.lastAccess < $1.lastAccess }

        var bytes = totalBytes
        var updated = entries

        for entry in sorted {
            if bytes <= maxBytes { break }
            let fileURL = directoryURL.appendingPathComponent(entry.fileName, isDirectory: false)
            try? fm.removeItem(at: fileURL)
            updated.removeValue(forKey: entry.id)
            bytes -= entry.size
        }

        entries = updated
        totalBytes = max(bytes, 0)
        persistManifest()
    }

    // MARK: - Public Cache Management
    public var totalSize: Int {
        totalBytes
    }

    public func currentTotalSize() async -> Int {
        await bootstrapIfNeeded()
        reconcileFilesOnDisk()
        return totalBytes
    }

    private func reconcileFilesOnDisk() {
        let fm = FileManager.default
        var updated: [String: Entry] = [:]
        var bytes = 0

        for entry in entries.values {
            let fileURL = directoryURL.appendingPathComponent(entry.fileName, isDirectory: false)
            guard let attributes = try? fm.attributesOfItem(atPath: fileURL.path),
                  let size = attributes[.size] as? NSNumber else {
                continue
            }
            let normalized = Entry(
                id: entry.id,
                fileName: entry.fileName,
                size: size.intValue,
                lastAccess: entry.lastAccess
            )
            updated[entry.id] = normalized
            bytes += normalized.size
        }

        if let files = try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            for fileURL in files where fileURL.pathExtension == "pcm16" {
                let id = fileURL.deletingPathExtension().lastPathComponent
                guard updated[id] == nil else { continue }
                let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                let size = values?.fileSize ?? 0
                let entry = Entry(
                    id: id,
                    fileName: fileURL.lastPathComponent,
                    size: size,
                    lastAccess: values?.contentModificationDate ?? Date()
                )
                updated[id] = entry
                bytes += size
            }
        }

        entries = updated
        totalBytes = bytes
        persistManifest()
    }

    /// 删除指定资产（清空记录时连带删除其音频）；manifest 未收录的同名文件也一并删除
    public func remove(_ ids: Set<String>) async {
        guard !ids.isEmpty else { return }
        await bootstrapIfNeeded()
        let fm = FileManager.default

        for id in ids {
            let fileName = entries[id]?.fileName ?? "\(id).pcm16"
            let fileURL = directoryURL.appendingPathComponent(fileName, isDirectory: false)
            try? fm.removeItem(at: fileURL)
            if let removed = entries.removeValue(forKey: id) {
                totalBytes -= removed.size
            }
        }

        totalBytes = max(totalBytes, 0)
        persistManifest()
    }

    public func clearAll() async {
        await bootstrapIfNeeded()
        let fm = FileManager.default

        for entry in entries.values {
            let fileURL = directoryURL.appendingPathComponent(entry.fileName, isDirectory: false)
            try? fm.removeItem(at: fileURL)
        }

        entries.removeAll()
        totalBytes = 0
        persistManifest()
    }

    public func clearOlderThan(_ days: Int) async {
        await bootstrapIfNeeded()
        let cutoff = Date().addingTimeInterval(-Double(days) * 24 * 60 * 60)
        let fm = FileManager.default
        var updated = entries

        for entry in entries.values where entry.lastAccess < cutoff {
            let fileURL = directoryURL.appendingPathComponent(entry.fileName, isDirectory: false)
            try? fm.removeItem(at: fileURL)
            updated.removeValue(forKey: entry.id)
            totalBytes -= entry.size
        }

        entries = updated
        totalBytes = max(totalBytes, 0)
        persistManifest()
    }
}

// MARK: - Cache Size Formatting
/// 两平台设置页共用的缓存大小展示格式。
/// 统一先经 `AudioAssetStore.currentTotalSize()` 对账磁盘，再用系统格式化输出，
/// 避免未对账的 manifest 记账值与手搓格式化造成两平台「清缓存」决策不一致。
@MainActor
public enum CacheSizeFormat {
    public static func text(byteCount: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
    }
}
