import SwiftUI
import MobaMacCore

struct PasteReview: Identifiable {
    let id = UUID()
    let text: String
    let destinations: [String]
    let send: @MainActor () -> Void

    static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }
}

struct PasteReviewView: View {
    let review: PasteReview
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("确认多行粘贴", systemImage: "doc.on.clipboard")
                .font(.title2.bold())
            Text("\(review.text.components(separatedBy: "\n").count - (review.text.hasSuffix("\n") ? 1 : 0)) 行 · \(review.destinations.count) 个目标")
                .font(.headline)
            ScrollView {
                VStack(alignment: .leading) {
                    ForEach(review.destinations.indices, id: \.self) { index in
                        Text(verbatim: review.destinations[index])
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 80)
            ScrollView([.vertical, .horizontal]) {
                Text(verbatim: review.text).font(.system(.body, design: .monospaced))
                    .textSelection(.enabled).padding(12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            Label(review.text.hasSuffix("\n") ? "末尾有换行，发送后可能立即执行全部命令" : "换行可能立即执行前面的命令",
                  systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("确认发送") { dismiss(); review.send() }.buttonStyle(.borderedProminent)
            }.controlSize(.large)
        }
        .padding(22).frame(width: 580, height: 460)
    }
}

struct HistorySearchView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var thisHost = true
    @State private var results: [CommandHistoryEntry] = []
    @State private var selection: String?
    @FocusState private var searching: Bool
    let pane: TerminalTabController

    private var selected: CommandHistoryEntry? { results.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("命令历史", systemImage: "clock.arrow.circlepath").font(.title2.bold())
                Spacer()
                Toggle("仅当前主机", isOn: $thisHost)
            }
            TextField("搜索命令", text: $query).textFieldStyle(.roundedBorder)
                .focused($searching).onSubmit { insert() }
                .onKeyPress(.downArrow) { move(1); return .handled }
                .onKeyPress(.upArrow) { move(-1); return .handled }
            ScrollViewReader { reader in
                List(results, selection: $selection) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: entry.command).font(.system(.body, design: .monospaced)).lineLimit(2)
                        Text(verbatim: "\(entry.hostKey) · 使用 \(entry.frequency) 次").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 3).tag(entry.id).id(entry.id)
                }
                .onChange(of: selection) { _, id in if let id { reader.scrollTo(id) } }
                .overlay { if results.isEmpty { Text("没有匹配的历史命令").foregroundStyle(.secondary) } }
            }
            HStack {
                Text("只填入当前终端，再按回车执行").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("填入终端") { insert() }.disabled(selected == nil).buttonStyle(.borderedProminent)
            }
        }
        .padding(18).frame(width: 610, height: 450)
        .onAppear { searching = true }
        .task(id: "\(thisHost)-\(query)") {
            let host = thisHost ? pane.session.historyHostKey : nil
            let term = query
            let history = app.commandHistoryStore
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled else { return }
            let rows = await Task.detached {
                history.search(term, hostKey: host, limit: 200).filter { OperationLog.safeCommand($0.command) != nil }
            }.value
            guard !Task.isCancelled else { return }
            results = rows
            selection = rows.first?.id
        }
    }

    private func move(_ offset: Int) {
        guard !results.isEmpty else { return }
        let i = results.firstIndex { $0.id == selection } ?? 0
        selection = results[min(max(i + offset, 0), results.count - 1)].id
    }

    private func insert() {
        guard let selected, app.activeTab === pane, !pane.isSensitivePrompt, pane.status == .connected else { return }
        pane.sendTextDirect(selected.command)
        dismiss()
    }
}
