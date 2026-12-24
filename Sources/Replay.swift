import Foundation
import Darwin

// Keep the root pinned. Resolve each parent without following symlinks.
private struct Folder {
    let fd: Int32
    init(_ snapshot: Snapshot) throws {
        fd = open(snapshot.root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        var s = stat()
        guard fd >= 0, fstat(fd, &s) == 0, Identity(s) == snapshot.id else {
            if fd >= 0 { close(fd) }
            throw Issue("目标目录已变化。")
        }
    }
    func at<T>(_ path: String, _ body: (Int32, String) throws -> T) throws -> T {
        var parts = path.components(separatedBy: "/")
        let name = parts.removeLast()
        var parent = dup(fd)
        guard parent >= 0 else { throw Issue("无法访问工作目录。") }
        defer { close(parent) }
        for part in parts {
            let next = openat(parent, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard next >= 0 else { throw Issue("父目录不可用。") }
            close(parent)
            parent = next
        }
        return try body(parent, name)
    }
    // Renaming changes both parent directories. A planned folder can only
    // be checked through the existing parent that will create it.
    func checkAccess(_ steps: [Step], before: Snapshot, undo: Bool = false) throws {
        var checked = Set<String>()
        for step in steps {
            if !undo {
                // Finder-hidden destinations are absent from the visible snapshot.
                let parent = (step.to as NSString).deletingLastPathComponent
                if before.items[step.to] == nil, parent.isEmpty || before.items[parent]?.directory == true,
                   let existing = try entry(step.to) {
                    guard before.changesCaseOnly(step), let from = step.from, try entry(from) == existing else {
                        throw Issue("目标「\(step.to)」已存在，可能是隐藏项目。不会覆盖。")
                    }
                }
            }
            for path in [step.from, step.to].compactMap({ $0 }) {
                let parent = path.split(separator: "/").dropLast().joined(separator: "/")
                guard checked.insert(parent).inserted else { continue }
                try at(path) { fd, _ in
                    let location = parent.isEmpty ? "工作目录" : "文件夹「\(parent)」"
                    var s = stat()
                    guard fstat(fd, &s) == 0 else { throw Issue("无法检查\(location)。") }
                    if let original = before.items[parent], original.directory, original.id != Identity(s) {
                        throw Issue("\(location)已被替换。请先恢复原文件夹，再重试。")
                    }
                    guard try !Entry(s).locked, faccessat(fd, ".", W_OK | X_OK, 0) == 0 else {
                        throw Issue("\(location)不可写，请检查写入权限。")
                    }
                }
            }
            if !undo && step.action == .mkdir { checked.insert(step.to) }
        }
    }

    func entry(_ path: String, forUndo: Bool = false) throws -> Entry? {
        try at(path) { parent, name in
            var s = stat()
            guard fstatat(parent, name, &s, AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno == ENOENT { return nil }
                throw Issue("无法检查「\(path)」。")
            }
            let item = try Entry(s)
            if forUndo {
                guard !item.locked else { throw Issue("「\(path)」已锁定，请解锁后重试。") }
                // An item ACL can bar renaming even if the parent is writable.
                guard faccessat(parent, name, _DELETE_OK, 0) == 0 else {
                    throw Issue("无权移走「\(path)」，请检查该项目的权限后重试。")
                }
            }
            return item
        }
    }

    func perform(_ step: Step, expected: Entry?, undo: Bool = false) throws -> Entry {
        try at(step.to) { dest, name in
            var s = stat()
            if let from = step.from {
                return try at(from) { source, file in
                    guard fstatat(source, file, &s, AT_SYMLINK_NOFOLLOW) == 0,
                          let expected, try Entry(s) == expected, !expected.directory else {
                        throw Issue("源文件已变化，已停止。")
                    }
                    guard renameatx_np(source, file, dest, name, UInt32(RENAME_EXCL)) == 0 else {
                        throw Issue("移动失败，目标可能已存在或不可写。")
                    }
                    return expected
                }
            }
            if undo {
                guard fstatat(dest, name, &s, AT_SYMLINK_NOFOLLOW) == 0,
                      let expected, expected.directory, try Entry(s) == expected,
                      unlinkat(dest, name, AT_REMOVEDIR) == 0 else {
                    throw Issue("文件夹已变化或不为空，已保留。")
                }
                return expected
            }
            guard mkdirat(dest, name, 0o755) == 0 else { throw Issue("新建文件夹失败，目标可能已存在。") }
            guard fstatat(dest, name, &s, AT_SYMLINK_NOFOLLOW) == 0 else { throw Issue("无法验证刚建的文件夹，请检查目录。") }
            return try Entry(s)
        }
    }
}

struct Receipt {
    fileprivate let snapshot: Snapshot
    fileprivate var actions: [(Step, Entry)] = []
    var root: URL { snapshot.root }

    // Simulate in reverse so a chain A → B → C can free B before restoring A.
    private func checkUndo(_ folder: Folder) throws -> Set<String> {
        var retained = Set<String>()
        try folder.checkAccess(actions.map { $0.0 }, before: snapshot, undo: true)
        let paths = Set(actions.flatMap { [$0.0.from, $0.0.to].compactMap { $0 } })
        var present = [String: Entry]()
        let destinations = Set(actions.map { $0.0.to })
        for path in paths { present[path] = try folder.entry(path, forUndo: destinations.contains(path)) }
        for (step, expected) in actions.reversed() {
            guard present.removeValue(forKey: step.to) == expected else {
                throw Issue("「\(step.to)」已变化，请检查后重试。")
            }
            if let original = step.from {
                guard present[original] == nil || (snapshot.changesCaseOnly(step) && present[original] == expected) else {
                    throw Issue("原位置「\(original)」已有同名项目。请先移开该项目，再重试。")
                }
                present[original] = expected
            } else {
                let children = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(step.to).path)
                for child in children {
                    let path = step.to + "/" + child
                    // Finder can leave metadata in an otherwise empty directory.
                    // Preserve it and its parents, without blocking file restores.
                    if child == ".DS_Store" || retained.contains(path) {
                        retained.insert(step.to)
                        present[step.to] = expected
                        continue
                    }
                    guard paths.contains(path), present[path] == nil else {
                        throw Issue("「\(step.to)」中另有「\(child)」，请先移开再重试。")
                    }
                }
            }
        }
        return retained
    }

    @discardableResult
    mutating func undo() throws -> Set<String> {
        let folder = try Folder(snapshot)
        defer { close(folder.fd) }
        let retained: Set<String>
        do { retained = try checkUndo(folder) }
        catch { throw Issue("本次撤销尚未改动文件。\(error.localizedDescription)") }
        while let (step, entry) = actions.last {
            let inverse = step.from.map { Step(step.to, to: $0) } ?? step
            if step.action != .mkdir || !retained.contains(step.to) {
                _ = try folder.perform(inverse, expected: entry, undo: true)
            }
            actions.removeLast()
        }
        return retained
    }
}

struct Replay {
    let snapshot: Snapshot
    let steps: [Step]
    private var sources: [Entry?] = []

    init(_ tape: Tape, _ values: [String: String], snapshot: Snapshot) throws {
        self.snapshot = snapshot
        steps = try tape.resolve(values)
        var files = snapshot.items.filter { !$0.value.directory }
        var directories = Set(snapshot.items.compactMap { $0.value.directory ? $0.key : nil })
        var taken = Set(snapshot.items.keys.map(snapshot.nameKey))
        for step in steps {
            let parent = step.to.split(separator: "/").dropLast().joined(separator: "/")
            guard parent.isEmpty || directories.contains(parent) else { throw Issue("缺少目标文件夹「\(parent)」。") }
            if snapshot.changesCaseOnly(step) {
                guard files[step.to] == nil && !directories.contains(step.to) else {
                    throw Issue("目标「\(step.to)」已存在，不会覆盖。")
                }
            } else if !taken.insert(snapshot.nameKey(step.to)).inserted {
                throw Issue("目标「\(step.to)」已存在，不会覆盖。")
            }
            if let from = step.from {
                guard let entry = files.removeValue(forKey: from) else { throw Issue("找不到源文件「\(from)」。") }
                guard !entry.locked else { throw Issue("「\(from)」已锁定，请解锁后重试。") }
                if !snapshot.changesCaseOnly(step) { taken.remove(snapshot.nameKey(from)) }
                files[step.to] = entry
                sources.append(entry)
            } else {
                directories.insert(step.to)
                sources.append(nil)
            }
        }
        let folder = try Folder(snapshot)
        defer { close(folder.fd) }
        try folder.checkAccess(steps, before: snapshot)
    }

    func run() throws -> Receipt {
        let current = try Snapshot(snapshot.root)
        guard current.id == snapshot.id, current.items == snapshot.items else { throw Issue("预览后目录已变化，请重新预览。") }
        let folder = try Folder(snapshot)
        defer { close(folder.fd) }
        try folder.checkAccess(steps, before: current)
        var receipt = Receipt(snapshot: snapshot)
        do {
            for (step, source) in zip(steps, sources) {
                let entry = try folder.perform(step, expected: source)
                receipt.actions.append((step, entry))
            }
        } catch {
            let reason = error.localizedDescription
            let retained: Set<String>
            do { retained = try receipt.undo() }
            catch { throw Issue("\(reason) 回退未完成，请检查目录。\(error.localizedDescription)") }
            throw Issue(reason + (retained.isEmpty ? " 已回退此前完成的步骤。" : " 已回退文件操作，含访达元数据的文件夹已保留。"))
        }
        return receipt
    }
}
