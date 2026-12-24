import Foundation

@main
struct CLI {
    static func message(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }
    static func main() {
        do {
            var args = Array(CommandLine.arguments.dropFirst())
            let apply = args.last == "--apply"
            if apply { args.removeLast() }
            guard args.count >= 2 else { throw Issue("用法：steptape record 目录 [参数=原文 …] 或 steptape 脚本.json 目录 [参数=值 …] [--apply]") }
            let input = args.removeFirst()
            let folder = URL(fileURLWithPath: args.removeFirst(), isDirectory: true)
            var values = [String:String]()
            var keys = [String]()
            for arg in args {
                let kv = arg.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                guard kv.count == 2, !kv[0].isEmpty, !kv[1].isEmpty, values[kv[0]] == nil else {
                    throw Issue("参数格式错误或重复。")
                }
                keys.append(kv[0])
                values[kv[0]] = kv[1]
            }
            if input == "record" {
                guard !apply else { throw Issue("录制时不能同时执行。") }
                let before = try Snapshot(folder)
                message("开始录制。完成文件整理后按回车生成脚本。")
                guard readLine() != nil else { throw Issue("录制已取消。") }
                var tape = try before.capture()
                for key in keys { tape = try tape.redacted(values[key]!, as: key) }
                guard !values.values.contains(where: { value in tape.paths.contains { $0.contains(value) } }) else {
                    throw Issue("参数名包含待脱敏原文，请换一个名字。")
                }
                FileHandle.standardOutput.write(try tape.encoded())
                return
            }
            let tape = try Tape.load(URL(fileURLWithPath: input))
            guard Set(keys) == Set(tape.parameters) else { throw Issue("所需参数：\(tape.parameters.joined(separator: "、"))") }
            let plan = try Replay(tape, values, snapshot: Snapshot(folder))
            print(plan.snapshot.root.path)
            for step in plan.steps { print(step.description) }
            if apply {
                _ = try plan.run()
                print("回放完成。")
            } else { print("仅预览。确认后加 --apply 执行。") }
        } catch {
            message(error.localizedDescription)
            exit(1)
        }
    }
}
