import SwiftUI
import Observation

@MainActor
@Observable
final class QRScannerController {
    var zoomFactor: CGFloat = 1
    var minZoomFactor: CGFloat = 1
    var maxZoomFactor: CGFloat = 6
    var isCameraReady = false
    var isTorchOn = false
    var isTorchAvailable = false
    @ObservationIgnored weak var camera: ScannerViewController?

    func configure(minZoom: CGFloat, maxZoom: CGFloat, torchAvailable: Bool) {
        minZoomFactor = minZoom
        maxZoomFactor = max(maxZoom, minZoom)
        zoomFactor = min(max(zoomFactor, minZoomFactor), maxZoomFactor)
        isCameraReady = true
        isTorchAvailable = torchAvailable
        if !torchAvailable {
            isTorchOn = false
        }
        camera?.applyZoom(zoomFactor)
        camera?.applyTorch(isTorchOn)
    }

    func markCameraUnavailable() {
        isCameraReady = false
        isTorchAvailable = false
        isTorchOn = false
    }

    func setZoom(_ factor: CGFloat) {
        zoomFactor = min(max(factor, minZoomFactor), maxZoomFactor)
        camera?.applyZoom(zoomFactor)
    }

    func adjustZoom(by delta: CGFloat) {
        setZoom(zoomFactor + delta)
    }

    func toggleTorch() {
        guard isTorchAvailable else { return }
        isTorchOn.toggle()
        camera?.applyTorch(isTorchOn)
    }

    func cameraDidDisappear() {
        isTorchOn = false
    }

    func focus(at point: CGPoint) {
        camera?.focus(at: point)
    }
}

struct QRScannerControlsBar: View {
    var controls: QRScannerController
    private let presets: [CGFloat] = [1, 2, 3]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            compactLayout
            stackedLayout
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 2)
        .padding(.vertical, 4)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .opacity(controls.isCameraReady ? 1 : 0.55)
    }

    private var compactLayout: some View {
        HStack(spacing: 2) {
            presetsView
            Spacer(minLength: 0)
            zoomView
        }
    }

    private var stackedLayout: some View {
        VStack(spacing: 4) {
            HStack(spacing: 2) {
                Spacer(minLength: 0)
                presetsView
                Spacer(minLength: 0)
            }
            HStack(spacing: 2) {
                Spacer(minLength: 0)
                zoomView
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder
    private var presetsView: some View {
        ForEach(presets, id: \.self) { factor in
            Button {
                controls.setZoom(factor)
            } label: {
                Text("\(Int(factor))×")
                    .font(.caption.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44)
                    .background(isSelected(factor) ? Color.appOrangeFill : Color.white.opacity(0.14), in: Capsule())
                    .foregroundStyle(isSelected(factor) ? Color.appOnAccent : Color.primary)
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(!controls.isCameraReady)
            .accessibilityLabel("\(Int(factor)) 倍")
            .accessibilityAddTraits(isSelected(factor) ? .isSelected : [])
        }
    }

    @ViewBuilder
    private var zoomView: some View {
        Button {
            controls.adjustZoom(by: -0.5)
        } label: {
            Image(systemName: "minus")
                .font(.subheadline.weight(.semibold))
                .frame(width: 44, height: 44)
                .background(Color.white.opacity(0.14), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(!controls.isCameraReady)
        .accessibilityLabel("缩小")
        Text(String(format: "%.1f×", controls.zoomFactor))
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.primary)
            .frame(minWidth: 32)
        Button {
            controls.adjustZoom(by: 0.5)
        } label: {
            Image(systemName: "plus")
                .font(.subheadline.weight(.semibold))
                .frame(width: 44, height: 44)
                .background(Color.white.opacity(0.14), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(!controls.isCameraReady)
        .accessibilityLabel("放大")
        if controls.isTorchAvailable {
            Button {
                controls.toggleTorch()
            } label: {
                Image(systemName: controls.isTorchOn ? "bolt.fill" : "bolt")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(controls.isTorchOn ? Color.appWarning : Color.primary)
                    .frame(width: 44, height: 44)
                    .background(Color.white.opacity(0.14), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel(controls.isTorchOn ? "关闭相机补光" : "打开相机补光")
        }
    }

    private func isSelected(_ factor: CGFloat) -> Bool {
        abs(controls.zoomFactor - factor) < 0.15
    }
}
