import SwiftUI

/// Live camera with the reference photo on top. Shared by both tabs so the overlay never shifts.
struct ViewfinderView: View {
    @ObservedObject var camera: CameraController
    @ObservedObject var overlay: OverlayModel
    let isEditing: Bool

    /// Resets even when the system cancels a gesture, which skips `onEnded`.
    @GestureState private var isGesturing = false
    @State private var offsetAtDragStart: CGSize?
    @State private var scaleAtPinchStart: CGFloat?
    @State private var zoomAtPinchStart: CGFloat?
    @State private var focusPoint: CGPoint?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(white: 0.1)
                CameraPreview(camera: camera)
                cameraMessage
                if let image = overlay.image, overlay.isVisible || isEditing, camera.status != .denied {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(overlay.scale)
                        .offset(x: overlay.offset.width * geo.size.width,
                                y: overlay.offset.height * geo.size.height)
                        .opacity(1 - overlay.transparency)
                        .allowsHitTesting(false)
                }
                if camera.status != .denied {
                    if isEditing {
                        Color.clear.contentShape(Rectangle()).gesture(placementGesture(in: geo.size))
                    } else {
                        Color.clear.contentShape(Rectangle())
                            .gesture(zoomGesture)
                            .simultaneousGesture(focusGesture)
                    }
                }
                if let focusPoint, !isEditing {
                    Rectangle()
                        .stroke(.yellow, lineWidth: 1.5)
                        .frame(width: 72, height: 72)
                        .position(focusPoint)
                        .allowsHitTesting(false)
                }
                Color.black
                    .opacity(camera.isCapturing ? 0.6 : 0)
                    .allowsHitTesting(false)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .aspectRatio(3 / 4, contentMode: .fit)
        .onChange(of: isGesturing) { _, active in
            guard !active else { return }
            offsetAtDragStart = nil
            scaleAtPinchStart = nil
            zoomAtPinchStart = nil
        }
        .task(id: focusPoint) {
            guard focusPoint != nil, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            focusPoint = nil
        }
    }

    @ViewBuilder private var cameraMessage: some View {
        switch camera.status {
        case .denied:
            VStack(spacing: 12) {
                Text("Overlaid needs camera access")
                Button("Open Settings") {
                    UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
                }
                .buttonStyle(.borderedProminent)
            }
        case .unavailable:
            Text("No camera on this device").foregroundStyle(.secondary)
        case .starting, .running:
            EmptyView()
        }
    }

    // Gestures write straight to the model so the sliders and percentages follow along live.
    private func placementGesture(in size: CGSize) -> some Gesture {
        DragGesture()
            .updating($isGesturing) { _, state, _ in state = true }
            .onChanged { value in
                let start = offsetAtDragStart ?? overlay.offset
                offsetAtDragStart = start
                overlay.offset = OverlayModel.clamp(CGSize(
                    width: start.width + value.translation.width / size.width,
                    height: start.height + value.translation.height / size.height))
            }
            .onEnded { _ in offsetAtDragStart = nil }
            .simultaneously(with: MagnifyGesture()
                .updating($isGesturing) { _, state, _ in state = true }
                .onChanged { value in
                    let start = scaleAtPinchStart ?? overlay.scale
                    scaleAtPinchStart = start
                    overlay.scale = OverlayModel.clamp(start * value.magnification)
                }
                .onEnded { _ in scaleAtPinchStart = nil })
    }

    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .updating($isGesturing) { _, state, _ in state = true }
            .onChanged { value in
                let start = zoomAtPinchStart ?? camera.zoom
                zoomAtPinchStart = start
                camera.setZoom(start * value.magnification)
            }
            .onEnded { _ in zoomAtPinchStart = nil }
    }

    private var focusGesture: some Gesture {
        SpatialTapGesture().onEnded { value in
            focusPoint = value.location
            camera.focus(at: value.location)
        }
    }
}
