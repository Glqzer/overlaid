import PhotosUI
import SwiftUI

struct ContentView: View {
    private enum Tab { case camera, overlay }

    @StateObject private var camera = CameraController()
    @StateObject private var overlay = OverlayModel()
    @Environment(\.scenePhase) private var scenePhase

    @State private var tab = Tab.camera
    @State private var pickedItem: PhotosPickerItem?
    @State private var isLoadingPhoto = false
    @State private var showingLastPhoto = false

    var body: some View {
        // Fixed heights around the viewfinder keep it the same size in both tabs.
        VStack(spacing: 0) {
            topBar.frame(height: 44)
            ViewfinderView(camera: camera, overlay: overlay, isEditing: tab == .overlay)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Group {
                if tab == .camera { cameraControls } else { overlayControls }
            }
            .frame(height: 144)
            tabBar.frame(height: 50)
        }
        .background(.black)
        .tint(.yellow)
        .dynamicTypeSize(...DynamicTypeSize.xLarge) // the control areas have fixed heights
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { camera.start() }
            if phase == .background { camera.stop() }
        }
        .onChange(of: pickedItem) { _, item in
            guard let item else { return }
            pickedItem = nil // so the same photo can be picked again
            Task { await loadOverlay(item) }
        }
        .sheet(isPresented: $showingLastPhoto) {
            if let photo = camera.lastPhoto {
                Image(uiImage: photo).resizable().scaledToFit().padding()
                    .presentationDragIndicator(.visible)
            }
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { camera.errorMessage != nil },
            set: { if !$0 { camera.errorMessage = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text(camera.errorMessage ?? "")
        }
    }

    private func loadOverlay(_ item: PhotosPickerItem) async {
        isLoadingPhoto = true
        defer { isLoadingPhoto = false }
        guard let data = try? await item.loadTransferable(type: Data.self), await overlay.load(data) else {
            camera.errorMessage = "That photo couldn't be loaded. Try a different one."
            return
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        let pickerTitle = overlay.image == nil ? "Upload Photo" : "Change Photo"
        return HStack {
            if tab == .camera {
                iconButton(camera.flashOn ? "bolt.fill" : "bolt.slash", label: "Flash") { camera.flashOn.toggle() }
                    .opacity(camera.hasFlash ? 1 : 0)
                    .disabled(!camera.hasFlash)
            } else {
                iconButton("arrow.counterclockwise", label: "Reset size and position") { overlay.resetPlacement() }
                    .disabled(overlay.image == nil)
            }
            Spacer()
            PhotosPicker(selection: $pickedItem, matching: .images) {
                if isLoadingPhoto {
                    ProgressView()
                } else {
                    Label(pickerTitle, systemImage: "photo.badge.plus")
                        .font(.subheadline.weight(.semibold))
                }
            }
            .disabled(isLoadingPhoto)
            Spacer()
            if tab == .camera {
                iconButton(overlay.isVisible ? "eye" : "eye.slash", label: "Show overlay") { overlay.isVisible.toggle() }
                    .opacity(overlay.image == nil ? 0 : 1)
                    .disabled(overlay.image == nil)
            } else {
                iconButton("trash", label: "Remove overlay") { overlay.remove() }
                    .disabled(overlay.image == nil)
            }
        }
        .padding(.horizontal, 8)
    }

    private func iconButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.title3).frame(width: 44, height: 44)
        }
        .accessibilityLabel(label)
    }

    // MARK: Camera tab

    private var cameraControls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                ForEach(camera.zoomPresets, id: \.self) { preset in
                    let isCurrent = preset == camera.zoomPresets.last { $0 <= camera.zoom + 0.01 }
                    Button { camera.setZoom(preset) } label: {
                        Text(zoomLabel(isCurrent ? camera.zoom : preset) + (isCurrent ? "×" : ""))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(isCurrent ? .yellow : .white)
                            .frame(width: 44, height: 34)
                            .background(.white.opacity(0.12), in: Capsule())
                    }
                }
            }
            HStack {
                Button { showingLastPhoto = true } label: {
                    Group {
                        if let photo = camera.lastPhoto {
                            Image(uiImage: photo).resizable().scaledToFill()
                        } else {
                            Color.white.opacity(0.12)
                        }
                    }
                    .frame(width: 50, height: 50)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .disabled(camera.lastPhoto == nil)
                .accessibilityLabel("Last photo")
                Spacer()
                Button { camera.capture() } label: {
                    Circle().fill(.white).padding(6)
                        .overlay(Circle().stroke(.white, lineWidth: 4))
                        .frame(width: 74, height: 74)
                }
                .disabled(camera.status != .running || camera.isCapturing)
                .accessibilityLabel("Take photo")
                Spacer()
                Button { camera.flip() } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.title2)
                        .foregroundStyle(.white)
                        .frame(width: 50, height: 50)
                        .background(.white.opacity(0.12), in: Circle())
                }
                .disabled(camera.isCapturing)
                .accessibilityLabel("Switch camera")
            }
            .padding(.horizontal, 28)
        }
    }

    private func zoomLabel(_ value: CGFloat) -> String {
        Double(value).formatted(.number.precision(.fractionLength(0...1)))
    }

    // MARK: Overlay Settings tab

    @ViewBuilder private var overlayControls: some View {
        if overlay.image == nil {
            Text("Upload a photo to line up your shot with it.")
                .foregroundStyle(.secondary)
        } else {
            VStack(spacing: 8) {
                sliderRow("Transparency", percent: overlay.transparency) {
                    Slider(value: $overlay.transparency, in: 0...1)
                }
                sliderRow("Size", percent: overlay.scale) {
                    // Log scale: 100% sits in the middle, 25% and 400% at the ends.
                    Slider(value: Binding(get: { log2(overlay.scale) }, set: { overlay.scale = pow(2, $0) }),
                           in: -2...2)
                }
                Text("Drag the photo to move it, pinch to resize")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
        }
    }

    private func sliderRow(_ title: String, percent: Double, @ViewBuilder slider: () -> some View) -> some View {
        HStack(spacing: 12) {
            Text(title).frame(width: 104, alignment: .leading)
            slider().accessibilityLabel(title)
            Text("\(Int((percent * 100).rounded()))%").monospacedDigit().frame(width: 50, alignment: .trailing)
        }
        .font(.subheadline)
    }

    // MARK: Tabs

    private var tabBar: some View {
        HStack {
            tabButton("Camera", symbol: "camera.fill", value: .camera)
            tabButton("Overlay Settings", symbol: "slider.horizontal.3", value: .overlay)
        }
    }

    private func tabButton(_ title: String, symbol: String, value: Tab) -> some View {
        Button { tab = value } label: {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 20))
                Text(title).font(.caption2)
            }
            .foregroundStyle(tab == value ? Color.yellow : .gray)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(tab == value ? .isSelected : [])
    }
}
