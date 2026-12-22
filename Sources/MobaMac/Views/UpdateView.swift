import SwiftUI
import MobaMacCore

@MainActor
final class UpdateController: ObservableObject {
    static let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.1.0"
    @Published private(set) var release: AppRelease?
    @Published private(set) var message = ""
    @Published private(set) var busy = false
    @Published private(set) var installed = false

    func check(automatic: Bool, notify: @escaping @MainActor () -> Void) {
        guard !busy, !installed else { return }
        let defaults = UserDefaults.standard
        if automatic, let last = defaults.object(forKey: "lastReleaseCheck") as? Date,
           Date().timeIntervalSince(last) < 86400 { return }
        busy = true
        message = "正在检查 GitHub 正式版本…"
        Task {
            defer { busy = false }
            do {
                let latest = try await AppRelease.latest()
                defaults.set(Date(), forKey: "lastReleaseCheck")
                release = AppRelease.newer(latest.version, than: Self.current) ? latest : nil
                message = release == nil ? "当前已是最新版本" : "可更新到 v\(latest.version)"
                if release != nil { notify() }
            } catch { message = "检查失败，\(error.localizedDescription)" }
        }
    }

    func install() {
        guard let release, !busy, !installed else { return }
        busy = true
        message = "正在下载并校验安装包…"
        Task {
            defer { busy = false }
            do {
                try await release.downloadAndInstall(at: Bundle.main.bundleURL)
                installed = true
                message = "已安装 v\(release.version)。处理完当前会话后，请退出并重新打开 MobaMac。"
            } catch { message = error.localizedDescription }
        }
    }
}

struct UpdateView: View {
    @ObservedObject var updater: UpdateController
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("MobaMac v\(UpdateController.current)", systemImage: "arrow.down.app").font(.title2.bold())
            HStack {
                if updater.busy { ProgressView().controlSize(.small) }
                Text(updater.message).textSelection(.enabled)
            }
            if let release = updater.release {
                ScrollView {
                    Text(verbatim: release.notes).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 152)
                Text("下载后将核对 GitHub 公布的 SHA-256 和应用本地签名。安装不会关闭现有会话。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Link("GitHub 发布页", destination: URL(string: "https://github.com/Cang34/MobaMac/releases/latest")!)
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                if updater.release != nil && !updater.installed {
                    Button("下载并安装") { updater.install() }.buttonStyle(.borderedProminent).disabled(updater.busy)
                }
            }
        }.padding(24).frame(width: 510)
    }
}
