import Foundation

/// Colima の VM に割り当てる CPU 数・メモリ・ディスク(GB 単位の整数)
struct ProfileResources: Equatable {
    var cpus: Int
    var memoryGiB: Int
    var diskGiB: Int

    /// `colima start` の既定値
    static let colimaDefault = ProfileResources(cpus: 2, memoryGiB: 2, diskGiB: 100)
}

/// プロファイルの作成・変更・削除で実行するコマンドを組み立てる(実行はしない)
enum ProfileCommands {
    /// colima のプロファイル名として受け付ける名前。先頭が "-" だと引数として解釈されるので英数字で始める。
    /// colima は "colima" を default、"colima-x" を x として扱うので、別名で既存プロファイルを指す名前は受け付けない
    static func isValidName(_ name: String) -> Bool {
        let lower = name.lowercased()
        guard lower != "colima", !lower.hasPrefix("colima-") else { return false }
        return name.range(of: "^[A-Za-z0-9][A-Za-z0-9_.-]*$", options: .regularExpression) != nil
    }

    /// 既存の名前と重なるか。macOS のファイルシステムは既定で大文字小文字を区別しないので、区別せずに比べる
    static func isTaken(_ name: String, existing: [String]) -> Bool {
        existing.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// 新規作成。colima の仕様で起動まで進み、docker context もこのプロファイルに切り替わる
    static func create(name: String, resources: ProfileResources) -> [[String]] {
        [["colima", "start", "--profile", name, "--runtime", "docker"] + flags(resources)]
    }

    /// 割り当ての変更。実行中なら止めてから起動し直す。
    /// 操作対象でないプロファイルは、起動しても docker context を切り替えない。
    /// colima は --activate を設定ファイルに保存するので、起動したあと true に戻す
    /// (実行中のプロファイルへの colima start は設定の保存だけして何もしない。context も切り替わらない)
    static func update(_ profile: ColimaProfile, to resources: ProfileResources, isTarget: Bool) -> [[String]] {
        var commands: [[String]] = []
        if profile.running { commands.append(["colima", "stop", "--profile", profile.name]) }
        let start = ["colima", "start", "--profile", profile.name] + flags(resources)
        if isTarget {
            commands.append(start)
        } else {
            commands.append(start + ["--activate=false"])
            commands.append(["colima", "start", "--profile", profile.name, "--activate=true"])
        }
        return commands
    }

    /// 削除。操作対象を消すときは、残りの実行中プロファイル(なければ default)へ context を切り替える
    /// (colima delete は context も消すので、消えた context 名が残らないようにする)
    static func delete(_ profile: ColimaProfile, deleteData: Bool, in snapshot: ColimaSnapshot) -> [[String]] {
        var commands = [["colima", "delete", "--profile", profile.name, "--force"] + (deleteData ? ["--data"] : [])]
        if snapshot.isColimaContext && snapshot.profile == profile.name {
            let next = snapshot.profiles.first { $0.name != profile.name && $0.running }
            commands.append(["docker", "context", "use", next?.dockerContext ?? "colima"])
        }
        return commands
    }

    /// 途中で失敗したときにエラーへ添える一言(止めたあと、起動し直す前に失敗した場合)
    static func failureNote(commands: [[String]], failedIndex: Int) -> String? {
        guard failedIndex > 0,
              let stopIndex = commands[..<failedIndex].lastIndex(where: { $0.starts(with: ["colima", "stop"]) }),
              // 止めたあとに起動が成功していれば動いている
              !commands[(stopIndex + 1)..<failedIndex].contains(where: { $0.starts(with: ["colima", "start"]) })
        else { return nil }
        let stop = commands[stopIndex]
        guard let index = stop.firstIndex(of: "--profile"), index + 1 < stop.count else { return nil }
        return "プロファイル \(stop[index + 1]) は停止したままです。"
    }

    private static func flags(_ resources: ProfileResources) -> [String] {
        ["--cpu", "\(resources.cpus)", "--memory", "\(resources.memoryGiB)", "--disk", "\(resources.diskGiB)"]
    }
}
