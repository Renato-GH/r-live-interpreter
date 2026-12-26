import Foundation

// MARK: - Active Record Registry
/// 正在被 ViewModel 使用的 Conversation / PracticeSession 登记表。
///
/// 设置页「清空记录」据此跳过进行中（含离页挂起保活）的会话：删掉 VM 仍持有的
/// SwiftData 对象，下一次读属性就会因 backing data 丢失而崩溃。
/// 按对象身份登记（同一 mainContext 下同一行只有一个实例），不读模型属性，
/// 因此对已删除的对象也安全；弱引用兜底，对象释放后自动失效。
public final class ActiveRecordRegistry: @unchecked Sendable {
    public static let shared = ActiveRecordRegistry()

    private struct Entry {
        weak var object: AnyObject?
        var count: Int
    }

    private let lock = NSLock()
    private var entries: [ObjectIdentifier: Entry] = [:]

    private init() {}

    public func contains(_ object: AnyObject) -> Bool {
        lock.withLock {
            guard let entry = entries[ObjectIdentifier(object)] else { return false }
            return entry.count > 0 && entry.object === object
        }
    }

    fileprivate func retain(_ object: AnyObject) -> ObjectIdentifier {
        let key = ObjectIdentifier(object)
        lock.withLock {
            if var entry = entries[key], entry.object === object {
                entry.count += 1
                entries[key] = entry
            } else {
                entries[key] = Entry(object: object, count: 1)
            }
        }
        return key
    }

    fileprivate func release(_ key: ObjectIdentifier) {
        lock.withLock {
            guard var entry = entries[key] else { return }
            entry.count -= 1
            if entry.count <= 0 || entry.object == nil {
                entries.removeValue(forKey: key)
            } else {
                entries[key] = entry
            }
        }
    }
}

/// ViewModel 持有的单条登记：换会话时释放旧登记，VM 释放时随 deinit 自动释放
public final class ActiveRecordLease: @unchecked Sendable {
    private let lock = NSLock()
    private var key: ObjectIdentifier?

    public init() {}

    public func update(_ object: AnyObject?) {
        let newKey = object.map { ActiveRecordRegistry.shared.retain($0) }
        let oldKey = lock.withLock {
            let old = key
            key = newKey
            return old
        }
        if let oldKey {
            ActiveRecordRegistry.shared.release(oldKey)
        }
    }

    deinit {
        if let key {
            ActiveRecordRegistry.shared.release(key)
        }
    }
}
