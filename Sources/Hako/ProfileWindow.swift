import AppKit
import SwiftUI

/// プロファイル管理ウィンドウの入力チェック(ビューから切り離してテストする)
enum ProfileForm {
    /// 有効な名前で、既存のプロファイル(一覧に出ないランタイムのものも含む)と重ならず、各値が 1 以上
    static func canCreate(name: String, resources: ProfileResources, existing: [String]) -> Bool {
        ProfileCommands.isValidName(name) && !ProfileCommands.isTaken(name, existing: existing) && isPositive(resources)
    }

    /// 今の割り当てが分かっていて、値が変わっていて、ディスクを縮めない
    static func canUpdate(_ profile: ColimaProfile, to resources: ProfileResources) -> Bool {
        guard let current = profile.resources else { return false }
        return resources != current && resources.diskGiB >= current.diskGiB && isPositive(resources)
    }

    /// default は Hako の前提なので消せない
    static func canDelete(_ profile: ColimaProfile) -> Bool {
        profile.name != "default"
    }

    private static func isPositive(_ r: ProfileResources) -> Bool {
        r.cpus >= 1 && r.memoryGiB >= 1 && r.diskGiB >= 1
    }

    /// 入力の上限(この Mac の CPU 数と搭載メモリ)
    static let maxCPUs = max(ProcessInfo.processInfo.activeProcessorCount, 1)
    static let maxMemoryGiB = max(Int(ProcessInfo.processInfo.physicalMemory >> 30), 1)
    static let maxDiskGiB = 2048
}

/// 一覧の行から呼ぶ操作。確認ダイアログはコントローラ側で出す
struct ProfileWindowActions {
    var create: (String, ProfileResources) -> Void
    var update: (ColimaProfile, ProfileResources) -> Void
    var delete: (ColimaProfile) -> Void
}

private enum ProfileSheet: Identifiable {
    case create
    case edit(ColimaProfile)

    var id: String {
        switch self {
        case .create: return "create"
        case .edit(let profile): return "edit-\(profile.name)"
        }
    }
}

struct ProfileWindowView: View {
    let store: StatusStore
    let actions: ProfileWindowActions
    @State private var sheet: ProfileSheet?

    private var busy: Bool { store.isBusy }

    var body: some View {
        VStack(spacing: 0) {
            if let snapshot = store.snapshot {
                if snapshot.profiles.isEmpty {
                    ContentUnavailableView("プロファイルがありません", systemImage: "server.rack",
                                           description: Text("Colima のプロファイルを取得できませんでした。"))
                } else {
                    List(snapshot.profiles, id: \.name) { profile in
                        row(profile, isTarget: snapshot.isColimaContext && snapshot.profile == profile.name)
                    }
                }
            } else {
                ProgressView("読み込み中…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack(spacing: 12) {
                if let message = store.busyMessage {
                    ProgressView().controlSize(.small)
                    Text(message).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    sheet = .create
                } label: {
                    Label("新規作成", systemImage: "plus")
                }
                .disabled(busy || store.snapshot == nil)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .frame(minWidth: 560, minHeight: 300)
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .create:
                CreateProfileSheet(existing: (store.snapshot?.allProfileNames ?? []) + (store.snapshot?.profiles.map(\.name) ?? []),
                                   onCancel: { self.sheet = nil },
                                   onCreate: { name, resources in
                                       self.sheet = nil
                                       actions.create(name, resources)
                                   })
            case .edit(let profile):
                EditProfileSheet(profile: profile,
                                 onCancel: { self.sheet = nil },
                                 onSave: { resources in
                                     self.sheet = nil
                                     actions.update(profile, resources)
                                 })
            }
        }
    }

    private func row(_ profile: ColimaProfile, isTarget: Bool) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(profile.running ? Color.green : Color.secondary.opacity(0.4))
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(profile.name).font(.body.weight(.medium))
                    if isTarget {
                        Image(systemName: "checkmark").foregroundStyle(.secondary)
                            .help("操作対象のプロファイル")
                    }
                    Text(profile.running ? "実行中" : "停止中").foregroundStyle(.secondary)
                }
                Text(Self.resourcesText(profile)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("変更") { sheet = .edit(profile) }
                .disabled(busy || profile.resources == nil)
                .help(profile.resources == nil ? "割り当てを取得できませんでした" : "")
            Button("削除", role: .destructive) { actions.delete(profile) }
                .disabled(busy || !ProfileForm.canDelete(profile))
                .help(ProfileForm.canDelete(profile) ? "" : "default プロファイルは削除できません")
        }
        .padding(.vertical, 4)
    }

    static func resourcesText(_ profile: ColimaProfile) -> String {
        guard let r = profile.resources else { return "割り当て不明" }
        return "CPU \(r.cpus)・メモリ \(r.memoryGiB)GB・ディスク \(r.diskGiB)GB"
    }
}

/// CPU・メモリ・ディスクの入力欄(作成と変更で共通)
private struct ResourceFields: View {
    @Binding var resources: ProfileResources
    var minDiskGiB = 1

    var body: some View {
        Stepper(value: $resources.cpus, in: 1...ProfileForm.maxCPUs) {
            LabeledContent("CPU", value: "\(resources.cpus)")
        }
        Stepper(value: $resources.memoryGiB, in: 1...ProfileForm.maxMemoryGiB) {
            LabeledContent("メモリ", value: "\(resources.memoryGiB) GB")
        }
        Stepper(value: $resources.diskGiB, in: minDiskGiB...max(ProfileForm.maxDiskGiB, minDiskGiB), step: 10) {
            LabeledContent("ディスク", value: "\(resources.diskGiB) GB")
        }
    }
}

private struct CreateProfileSheet: View {
    let existing: [String]
    let onCancel: () -> Void
    let onCreate: (String, ProfileResources) -> Void
    @State private var name = ""
    @State private var resources = ProfileResources.colimaDefault

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("新しいプロファイル").font(.headline)
            Form {
                TextField("名前", text: $name)
                ResourceFields(resources: $resources)
            }
            Text("作成すると起動し、操作対象がこのプロファイルに切り替わります。名前は英数字で始め、英数字と - _ . が使えます。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("キャンセル", action: onCancel).keyboardShortcut(.cancelAction)
                Button("作成") { onCreate(name, resources) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!ProfileForm.canCreate(name: name, resources: resources, existing: existing))
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}

private struct EditProfileSheet: View {
    let profile: ColimaProfile
    let onCancel: () -> Void
    let onSave: (ProfileResources) -> Void
    @State private var resources: ProfileResources

    init(profile: ColimaProfile, onCancel: @escaping () -> Void, onSave: @escaping (ProfileResources) -> Void) {
        self.profile = profile
        self.onCancel = onCancel
        self.onSave = onSave
        _resources = State(initialValue: profile.resources ?? .colimaDefault)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("プロファイル \(profile.name) の割り当て").font(.headline)
            Form {
                ResourceFields(resources: $resources, minDiskGiB: profile.diskGiB ?? 1)
            }
            Text(profile.running
                 ? "ディスクは増やせますが、減らせません。変更すると VM を再起動します。"
                 : "ディスクは増やせますが、減らせません。変更するとこのプロファイルを起動します。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("キャンセル", action: onCancel).keyboardShortcut(.cancelAction)
                Button(profile.running ? "変更" : "変更して起動") { onSave(resources) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!ProfileForm.canUpdate(profile, to: resources))
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}

@MainActor
final class ProfileWindowController: NSWindowController, NSWindowDelegate {
    private let store: StatusStore
    private let commands: CommandCenter

    init(store: StatusStore, commands: CommandCenter) {
        self.store = store
        self.commands = commands
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 380),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "プロファイル管理"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        let actions = ProfileWindowActions(
            create: { [weak self] name, resources in self?.commands.createProfile(name: name, resources: resources) },
            update: { [weak self] profile, resources in self?.update(profile, to: resources) },
            delete: { [weak self] profile in self?.confirmDelete(profile) }
        )
        let hostingController = NSHostingController(rootView: ProfileWindowView(store: store, actions: actions))
        hostingController.sizingOptions = []
        window.contentViewController = hostingController
        window.setContentSize(NSSize(width: 640, height: 380))
        window.minSize = NSSize(width: 560, height: 300)
        // 初回は中央に置き、保存済みの位置とサイズがあればそれで上書きする
        window.center()
        window.setFrameUsingName("HakoProfileWindow")
        window.setFrameAutosaveName("HakoProfileWindow")
        window.delegate = self
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func open() {
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        store.refresh()
    }

    /// 処理中や、シート・確認ダイアログの表示中は閉じない
    func windowShouldClose(_ sender: NSWindow) -> Bool { !store.isBusy && sender.attachedSheet == nil }

    /// 実行中のプロファイルは再起動を確認してから変更する。
    /// シートを開いたあとに状態が変わることがあるので、最新のスナップショットで判断する
    private func update(_ profile: ColimaProfile, to resources: ProfileResources) {
        let running = store.snapshot?.profiles.first(where: { $0.name == profile.name })?.running ?? profile.running
        guard running, let window else {
            commands.updateProfile(profile.name, to: resources, confirmedRunning: running)
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "プロファイル \(profile.name) を再起動します"
        alert.informativeText = "動いているコンテナは止まります。"
        alert.addButton(withTitle: "再起動して変更")
        alert.addButton(withTitle: "キャンセル")
        // SwiftUI のシートが閉じ切ってから出す(シートが残っていると表示できない)
        DispatchQueue.main.async {
            alert.beginSheetModal(for: window) { [weak self] response in
                guard response == .alertFirstButtonReturn else { return }
                self?.commands.updateProfile(profile.name, to: resources, confirmedRunning: true)
            }
        }
    }

    private func confirmDelete(_ profile: ColimaProfile) {
        guard ProfileForm.canDelete(profile), let window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "プロファイル \(profile.name) を削除しますか？"
        alert.informativeText = "元に戻せません。"
        let deleteData = NSButton(checkboxWithTitle: "イメージとボリュームも削除する", target: nil, action: nil)
        deleteData.state = .on
        alert.accessoryView = deleteData
        alert.addButton(withTitle: "削除")
        alert.addButton(withTitle: "キャンセル")
        alert.buttons.first?.hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.commands.deleteProfile(profile.name, deleteData: deleteData.state == .on)
        }
    }
}
