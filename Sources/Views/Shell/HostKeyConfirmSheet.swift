import AppKit
import SwiftUI

struct HostKeyConfirmSheet: View {
    @Bindable var store: MonitorStore
    let challenge: HostKeyChallenge

    @Environment(\.dismiss) private var dismiss
    @State private var copiedFingerprint: Bool = false

    init(store: MonitorStore, challenge: HostKeyChallenge) {
        self.store = store
        self.challenge = challenge
    }

    private var hostAddressDisplay: String {
        challenge.port == 22 ? challenge.host : "\(challenge.host):\(challenge.port)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Header
            HStack(alignment: .top, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(.yellow.opacity(0.16))
                        .frame(width: 44, height: 44)
                    Image(systemName: "lock.shield.fill")
                        .font(.title2)
                        .foregroundStyle(.orange)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("验证未知主机密钥")
                        .font(.headline)
                    Text("首次连接到此 SSH 服务器，~/.ssh/known_hosts 中尚未记录其公钥，请核对指纹后再决定是否信任。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // Key Metadata Card
            VStack(alignment: .leading, spacing: 12) {
                detailRow(label: "目标主机", value: hostAddressDisplay, monospaced: true)
                Divider()
                detailRow(label: "密钥类型", value: challenge.keyType, monospaced: true)
                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("SHA-256 指纹")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(challenge.fingerprintSHA256, forType: .string)
                            copiedFingerprint = true
                            Task {
                                try? await Task.sleep(for: .seconds(1.5))
                                copiedFingerprint = false
                            }
                        } label: {
                            Label(copiedFingerprint ? "已复制" : "复制指纹", systemImage: copiedFingerprint ? "checkmark" : "doc.on.doc")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                    }

                    Text(challenge.fingerprintSHA256)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            .padding(14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            }

            // Security Note
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
                Text("点击「信任并保存」会将该主机公钥写入 ~/.ssh/known_hosts 并继续建立连接；如无法确认该服务器身份，请点击「拒绝」以防范中间人攻击。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            // Actions
            HStack {
                Spacer()
                Button("拒绝") {
                    store.rejectHostKey(challenge)
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("信任并保存") {
                    store.approveHostKey(challenge)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 490)
    }

    private func detailRow(label: String, value: String, monospaced: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 74, alignment: .leading)

            Text(value)
                .font(monospaced ? .system(.callout, design: .monospaced) : .callout)
                .monospacedDigit()
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

#Preview("主机密钥确认") {
    HostKeyConfirmSheet(
        store: MonitorStore(services: .stub),
        challenge: PreviewFixtures.sampleHostKeyChallenge
    )
}
