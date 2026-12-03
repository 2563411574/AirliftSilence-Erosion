//
//  CallSilenceView.swift
//  Erosion
//
//  AirliftSilence x Erosion fusion.
//  On-device replacement of the call-recording disclosure audio.
//

import SwiftUI
import UniformTypeIdentifiers

struct CallSilenceView: View {
    @State private var statuses: [String: CallSilenceStatus] = [:]
    @State private var busy = false
    @State private var lastMessage = ""
    @State private var confirmSilence = false
    @State private var confirmRestore = false
    @State private var importTarget: CallSilenceTarget?
    @State private var showImporter = false
    @AppStorage("callSilenceForceUnsupported") private var forceUnsupported = false

    private var compat: CallSilenceCompat.Verdict { CallSilenceCompat.verdict() }

    var body: some View {
        List {
            compatSection
            targetsSection
            actionsSection
            maintenanceSection
            advancedSection
        }
        .navigationTitle("通话录音静音")
        .onAppear(perform: refresh)
        .alert("确认静音提示音？", isPresented: $confirmSilence) {
            Button("取消", role: .cancel) {}
            Button("静音并写入设备", role: .destructive) { silence() }
        } message: {
            Text("将先备份原版，再用 AirliftSilence 的无声音频覆盖设备上的两个文件。每一步都会回读校验，原始文件保留在 App 内。")
        }
        .alert("确认恢复原版？", isPresented: $confirmRestore) {
            Button("取消", role: .cancel) {}
            Button("恢复", role: .destructive) { restore() }
        } message: {
            Text("将用本地备份覆盖设备上的两个提示音文件，并做逐字节回读校验。")
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: false
        ) { result in
            guard let target = importTarget else { return }
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                run("导入 \(target.displayName)") {
                    CallSilenceEngine.shared.importOriginal(fileName: target.fileName, from: url)
                }
            case .failure(let err):
                Alertinator.shared.alert(title: "选择文件失败", body: err.localizedDescription)
            }
        }
    }

    // MARK: - sections

    private var compatSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: compat.isBlocked ? "xmark.octagon.fill" : "checkmark.seal.fill")
                        .foregroundStyle(compat.isBlocked ? .red : .green)
                    Text(compat.isBlocked ? "当前系统无法使用" : "设备端替换路径可用")
                        .font(.body.weight(.semibold))
                }
                Text(compat.summary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(CallSilenceCompat.airtrafficStatus())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        } header: {
            HeaderLabel("兼容性", symbol: "cpu")
        }
    }

    private var targetsSection: some View {
        Section {
            ForEach(CallSilenceCatalog.targets) { target in
                targetRow(target)
            }
        } header: {
            HeaderLabel("提示音文件", symbol: "waveform")
        } footer: {
            Text("开始提示音在录音开始时播放，结束提示音在录音结束时播放。备份位于 App 的 Documents/CallSilenceBackup/。若替换后仍听到提示音，先 Respring 一次再试。")
        }
    }

    private var actionsSection: some View {
        Section {
            Button {
                run("备份原版") {
                    let ok = CallSilenceEngine.shared.prepareBackup()
                    return (ok, ok ? "两个原版提示音已备份并校验。" : "备份不完整，详见日志。")
                }
            } label: {
                ButtonLabel("备份原版提示音", symbol: "arrow.down.doc")
            }
            .disabled(busy)

            Button {
                confirmSilence = true
            } label: {
                ButtonLabel("静音两个提示音", symbol: "speaker.slash")
            }
            .disabled(busy || (compat.isBlocked && !forceUnsupported))

            Button {
                confirmRestore = true
            } label: {
                ButtonLabel("从备份恢复原版", symbol: "arrow.uturn.backward")
            }
            .disabled(busy)

            Button {
                exportSnapshot()
            } label: {
                ButtonLabel("导出当前设备文件", symbol: "square.and.arrow.up")
            }
            .disabled(busy)
        } header: {
            HeaderLabel("操作", symbol: "wrench.and.screwdriver")
        } footer: {
            if busy {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("处理中…")
                }
            } else if !lastMessage.isEmpty {
                Text(lastMessage)
            }
        }
    }

    private var maintenanceSection: some View {
        Section {
            Menu {
                ForEach(CallSilenceCatalog.targets) { t in
                    Button(t.displayName) {
                        importTarget = t
                        showImporter = true
                    }
                }
            } label: {
                ButtonLabel("导入原版备份…", symbol: "square.and.arrow.down")
            }
            .disabled(busy)

            Button {
                refresh()
            } label: {
                ButtonLabel("重新检测状态", symbol: "arrow.clockwise")
            }
            .disabled(busy)
        } header: {
            HeaderLabel("维护", symbol: "externaldrive")
        } footer: {
            Text("若设备已被其它工具静音、本地没有真原版，可导入从完整备份 / IPSW 提取的原文件，再执行恢复。")
        }
    }

    private var advancedSection: some View {
        Section {
            Toggle(isOn: $forceUnsupported) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("解除版本限制（仅调试）")
                    Text("打开后即使判定为不支持也允许发起操作。没有可用扩展时写入会被拒绝，错误会写进日志。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            HeaderLabel("高级", symbol: "exclamationmark.triangle")
        }
    }

    // MARK: - rows

    @ViewBuilder
    private func targetRow(_ target: CallSilenceTarget) -> some View {
        let st = statuses[target.fileName] ?? CallSilenceStatus()
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(target.displayName).font(.body.weight(.medium))
                Spacer()
                stateBadge(st.state)
            }
            Text(target.fileName)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            HStack(spacing: 12) {
                Text(!st.accessible ? "无沙盒访问" : st.sizeText)
                Text("SHA \(st.sha256.prefix(10))")
                if st.backupValid {
                    Label("备份有效", systemImage: "checkmark.circle")
                } else if st.backedUp {
                    Label("备份异常", systemImage: "exclamationmark.triangle")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            if let d = st.lastApplied {
                Text("上次静音: \(d.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private func stateBadge(_ state: CallSilenceFileState) -> some View {
        let color: Color = {
            switch state {
            case .original: return .green
            case .silenced: return .blue
            case .modified: return .orange
            case .unknown: return .gray
            }
        }()
        Text(state.label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    // MARK: - actions

    private func refresh() {
        DispatchQueue.global(qos: .userInitiated).async {
            let st = CallSilenceEngine.shared.status()
            DispatchQueue.main.async { statuses = st }
        }
    }

    private func run(_ title: String, _ work: @escaping () -> (Bool, String)) {
        guard !busy else { return }
        busy = true
        lastMessage = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let (ok, msg) = work()
            Task { @MainActor in
                busy = false
                lastMessage = msg
                Haptic.shared.notify(ok ? .success : .error)
                Alertinator.shared.alert(title: ok ? "\(title)完成" : "\(title)未完成", body: msg)
                refresh()
            }
        }
    }

    private func silence() {
        run("静音") {
            let (ok, messages) = CallSilenceEngine.shared.silenceAll()
            return (ok, messages.joined(separator: "\n"))
        }
    }

    private func restore() {
        run("恢复") {
            let (ok, messages) = CallSilenceEngine.shared.restoreAll()
            return (ok, messages.joined(separator: "\n"))
        }
    }

    private func exportSnapshot() {
        guard !busy else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let url = CallSilenceEngine.shared.exportCurrent()
            Task { @MainActor in
                busy = false
                guard let url else {
                    Alertinator.shared.alert(title: "导出失败", body: "设备文件不可读，请检查日志。")
                    return
                }
                presentShareSheet(with: url)
            }
        }
    }
}

#Preview {
    CallSilenceView()
}
