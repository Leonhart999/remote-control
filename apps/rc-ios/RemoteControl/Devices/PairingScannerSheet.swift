import AVFoundation
import SwiftUI

struct PairingScannerSheet: View {
    let onCode: (String) -> Void
    let openSettings: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var permission = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var failed = false
    @State private var unrelated = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if permission == .authorized && !failed && phase == .active {
                    PairingCamera(onCode: onCode, onUnrelated: { unrelated = true }, onFailure: { failed = true })
                        .accessibilityHidden(true)
                    Text(unrelated ? "这不是连接码或中转码，请扫描电脑上的配对二维码。" : "将摄像头对准电脑上的连接码或中转码。")
                        .padding([.horizontal, .bottom])
                } else if permission == .denied {
                    Text("未获准使用相机。你可以在设置中允许访问，或返回粘贴连接码。")
                    Button("前往设置", action: openSettings)
                } else if permission == .restricted || failed {
                    Text("相机不可用。你可以返回粘贴连接码。")
                    if failed { Button("重试") { failed = false; unrelated = false } }
                } else {
                    ProgressView("正在打开相机")
                }
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal)
            .navigationTitle("扫描二维码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("返回") { dismiss() } } }
            .task(id: phase) {
                guard phase == .active else { return }
                if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
                    _ = await AVCaptureDevice.requestAccess(for: .video)
                }
                guard !Task.isCancelled else { return }
                permission = AVCaptureDevice.authorizationStatus(for: .video)
            }
        }
        .presentationDetents([.large])
    }
}
