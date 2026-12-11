import SwiftUI
import AVFoundation

@main
struct BolinhaCamApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

struct ContentView: View {
    @StateObject private var cam = CameraManager()
    @State private var started = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreview(session: cam.session).ignoresSafeArea()

            VStack {
                HStack(spacing: 8) {
                    pill(cam.isConnected ? "Mac conectado (USB)" : "Mac desconectado",
                         color: cam.isConnected ? .green : .red)
                    pill(String(format: "%.0f fps", cam.measuredFPS),
                         color: cam.measuredFPS >= 235 ? .green : .orange)
                    pill(cam.formatText, color: .gray)
                    pill(cam.exposureText, color: .gray)
                    Spacer()
                }
                if let err = cam.errorMessage {
                    Text(err).font(.callout).padding(8).background(.red.opacity(0.8)).cornerRadius(8)
                }
                Spacer()
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Perdidos – câmera: \(cam.droppedCapture) · codificador: \(cam.droppedEncoder) · cabo: \(cam.droppedNetwork)")
                        Text(String(format: "Envio: %.0f Mbit/s", cam.sentMbps))
                    }
                    .font(.caption.monospacedDigit())
                    .padding(8).background(.black.opacity(0.55)).cornerRadius(8)

                    Spacer()

                    VStack(spacing: 6) {
                        Picker("Exposição", selection: $cam.shutterDenominator) {
                            Text("1/240").tag(240)
                            Text("1/500").tag(500)
                            Text("1/1000").tag(1000)
                            Text("1/2000").tag(2000)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 260)
                        .disabled(cam.isLocked)
                        Button(cam.isLocked ? "Destravar exposição/foco/branco" : "Travar exposição/foco/branco") {
                            cam.isLocked ? cam.unlockSettings() : cam.lockSettings()
                        }
                        .buttonStyle(.bordered)
                        .tint(cam.isLocked ? .yellow : .white)
                    }
                    .padding(8).background(.black.opacity(0.55)).cornerRadius(10)

                    Button {
                        cam.setStreaming(!cam.isStreaming)
                    } label: {
                        Text(cam.isStreaming ? "Parar" : "Transmitir")
                            .font(.headline)
                            .frame(width: 110, height: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(cam.isStreaming ? .red : .green)
                }
            }
            .foregroundStyle(.white)
            .padding()
        }
        .statusBarHidden()
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            if !started { started = true; cam.start(); cam.setStreaming(true) }
        }
    }

    private func pill(_ text: String, color: Color) -> some View {
        Text(text).font(.caption.bold().monospacedDigit())
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(color.opacity(0.75)).cornerRadius(6)
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        override func layoutSubviews() {
            super.layoutSubviews()
            if let c = previewLayer.connection, c.isVideoRotationAngleSupported(0) { c.videoRotationAngle = 0 }
        }
    }

    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspect
        return v
    }

    func updateUIView(_ uiView: PreviewView, context: Context) { uiView.setNeedsLayout() }
}
