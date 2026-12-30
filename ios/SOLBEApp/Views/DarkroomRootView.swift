import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct DarkroomRootView: View {
    @Bindable var viewModel: EditorViewModel
    let mcp: MCPController
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.scenePhase) private var scenePhase

    private struct LensStudioSession: Identifiable {
        let id = UUID()
        let snapshot: EditorViewModel.LensStudioInputSnapshot
    }

    @State private var selectedTab: DarkroomTab = .film
    @State private var showPhotosPicker = false
    @State private var showFileImporter = false
    @State private var showExportSheet = false
    @State private var showPhotoInfoSheet = false
    @State private var showAbout = false
    @State private var showBenchmarkSheet = false
    @State private var showMCP = false
    @State private var lensStudioSession: LensStudioSession?
    @State private var isFullscreenPreview = false
    @State private var previewFraction: CGFloat = 0.49
    @GestureState private var dividerDrag: CGFloat = 0
    @State private var pickedPhotoItem: PhotosPickerItem?

    private let supportedImportTypes: [UTType] = {
        var types: [UTType] = [.rawImage, .image, .tiff, .png, .jpeg, .heic]
        if let dng = UTType("com.adobe.raw-image") {
            types.insert(dng, at: 0)
        }
        return types
    }()

    var body: some View {
        VStack(spacing: 0) {
            if !isFullscreenPreview {
                topBar
                lensUnavailableReason
                    .font(DarkroomFont.note)
                    .foregroundStyle(DarkroomTheme.textSecondary)
                    .padding(.bottom, 3)
                Rectangle()
                    .fill(DarkroomTheme.border)
                    .frame(height: 0.5)
            }
            mainWorkspace
        }
        .background(DarkroomTheme.background.ignoresSafeArea())
        .onChange(of: viewModel.originalUIImage == nil) { _, isEmpty in
            if isEmpty && isFullscreenPreview {
                isFullscreenPreview = false
            }
        }
        .photosPicker(
            isPresented: $showPhotosPicker,
            selection: $pickedPhotoItem,
            matching: .images,
            preferredItemEncoding: .current,
            photoLibrary: .shared()
        )
        .onChange(of: pickedPhotoItem) { _, newItem in
            guard let newItem else { return }
            pickedPhotoItem = nil
            Task {
                await viewModel.importFromPhotosPicker(newItem)
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: supportedImportTypes,
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    Task { await viewModel.importFromFileURL(url) }
                }
            case .failure(let error):
                viewModel.errorMessage = EditorViewModel.userMessage(for: error)
            }
        }
        .onOpenURL { url in
            Task { await viewModel.importFromFileURL(url) }
        }
        .onChange(of: scenePhase, initial: true) { _, newPhase in
            viewModel.scenePhaseChanged(newPhase)
            mcp.scenePhaseChanged(newPhase)
        }
        .sheet(isPresented: $showExportSheet) {
            ExportSheetView(viewModel: viewModel)
        }
        .sheet(isPresented: $showPhotoInfoSheet) {
            PhotoInfoSheetView(viewModel: viewModel)
        }
        .sheet(isPresented: $showAbout) { AboutSheetView() }
        .sheet(isPresented: $showMCP) { MCPSheetView(controller: mcp) }
        .sheet(isPresented: $showBenchmarkSheet) {
            BenchmarkSheetView(viewModel: viewModel)
        }
        .fullScreenCover(item: $lensStudioSession) { session in
            LensStudioView(editorViewModel: viewModel, snapshot: session.snapshot)
        }
        .alert("Error", isPresented: Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
    }

    private var mainWorkspace: some View {
        GeometryReader { geo in
            if isFullscreenPreview {
                PreviewCanvasView(viewModel: viewModel, isFullscreen: $isFullscreenPreview)
                    .clipped()
                    .contentShape(Rectangle())
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if horizontalSizeClass == .regular || verticalSizeClass == .compact {
                HStack(spacing: 0) {
                    PreviewCanvasView(viewModel: viewModel, isFullscreen: $isFullscreenPreview)
                        .clipped()
                        .contentShape(Rectangle())
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Rectangle()
                        .fill(DarkroomTheme.border)
                        .frame(width: 0.5)
                    ControlsDockView(viewModel: viewModel, selectedTab: $selectedTab)
                        .frame(width: horizontalSizeClass == .regular ? 370 : min(340, geo.size.width * 0.42))
                }
            } else {
                let height = geo.size.height
                let limit = min(190, height * 0.35)
                let base = max(limit, min(height - limit, height * previewFraction))
                VStack(spacing: 0) {
                    PreviewCanvasView(viewModel: viewModel, isFullscreen: $isFullscreenPreview)
                        .clipped()
                        .contentShape(Rectangle())
                        .frame(height: base)
                    divider(height: height, base: base, limit: limit)
                        .zIndex(1)
                    ControlsDockView(viewModel: viewModel, selectedTab: $selectedTab)
                        .frame(maxHeight: .infinity)
                }
            }
        }
    }

    private func divider(height: CGFloat, base: CGFloat, limit: CGFloat) -> some View {
        func clamped(_ value: CGFloat) -> CGFloat { min(height - limit, max(limit, value)) }
        return Capsule()
            .fill(DarkroomTheme.textSecondary)
            .frame(width: 42, height: 4)
            .frame(maxWidth: .infinity, minHeight: 24)
            .background(DarkroomTheme.panel)
            .contentShape(Rectangle())
            .offset(y: clamped(base + dividerDrag) - base)
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .updating($dividerDrag) { value, drag, _ in drag = value.translation.height }
                .onEnded { value in
                    previewFraction = clamped(base + value.translation.height) / max(1, height)
                })
            .onTapGesture(count: 2) { previewFraction = 0.49 }
            .accessibilityLabel("Preview height")
            .accessibilityValue(Text("\(Int(previewFraction * 100))%"))
            .accessibilityAdjustableAction { direction in
                previewFraction = clamped(base + (direction == .increment ? 32 : -32)) / max(1, height)
            }
    }

    @ViewBuilder private var lensUnavailableReason: some View {
        if viewModel.originalUIImage != nil && !viewModel.isDecodingRAW {
            if !viewModel.hasOpticalEXIF {
                Text("Lens unavailable · Missing optical EXIF")
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 5) {
            Menu {
                Button {
                    showPhotosPicker = true
                } label: {
                    Label("Photos Library", systemImage: "photo.on.rectangle.angled")
                }
                Button {
                    showFileImporter = true
                } label: {
                    Label("Files", systemImage: "folder")
                }
                Divider()
                Button {
                    Task { await viewModel.loadSampleChart() }
                } label: {
                    Label("Test Chart", systemImage: "photo")
                }
                Divider()
                Button {
                    showBenchmarkSheet = true
                } label: {
                    Label("Benchmark", systemImage: "gauge.with.dots.needle.67percent")
                }
                Button {
                    showMCP = true
                } label: {
                    Label {
                        Text(verbatim: "MCP")
                    } icon: {
                        Image(systemName: "network")
                    }
                }
                Button {
                    showAbout = true
                } label: {
                    Label("About & Licenses", systemImage: "info.circle")
                }
            } label: {
                Text("Import")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(DarkroomTheme.textPrimary)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minHeight: 44).contentShape(Rectangle())
            }

            if viewModel.originalUIImage != nil {
                Button {
                    showPhotoInfoSheet = true
                } label: {
                    sourceTelemetryLabel.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .lineLimit(1)
                .fixedSize()
                .layoutPriority(-1)
                .accessibilityLabel("Photo Info")
            }

            Spacer(minLength: 4)

            Button {
                DarkroomHaptics.tick()
                if let snap = viewModel.makeLensStudioSnapshot() {
                    lensStudioSession = LensStudioSession(snapshot: snap)
                }
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "camera.aperture")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(
                            !viewModel.isLensEmulationAvailable
                                ? DarkroomTheme.textMuted
                                : (viewModel.lensSettings.isActive ? DarkroomTheme.accent : DarkroomTheme.textSecondary)
                        )
                        .opacity(viewModel.isLensEmulationAvailable ? 1.0 : 0.45)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())

                    if viewModel.lensSettings.isActive && viewModel.isLensEmulationAvailable {
                        Circle()
                            .fill(DarkroomTheme.accent)
                            .frame(width: 5, height: 5)
                            .offset(x: -9, y: 9)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(!viewModel.isLensEmulationAvailable)
            .accessibilityLabel("Lens Emulation")

            Button {
                DarkroomHaptics.detent()
                viewModel.resetParameters()
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(DarkroomTheme.textSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Reset")

            Button {
                showExportSheet = true
            } label: {
                Text("Export")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(
                        (!viewModel.renderState.hasRenderedImage || viewModel.isExporting)
                            ? DarkroomTheme.textMuted
                            : DarkroomTheme.accent
                    )
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!viewModel.renderState.hasRenderedImage || viewModel.isExporting)
        }
        .padding(.horizontal, 14)
        .background(DarkroomTheme.background)
    }

    private var sourceTelemetryLabel: some View {
        let baseTitle: LocalizedStringKey = {
            switch viewModel.sourceKind {
            case .appleProRAW: return "ProRAW"
            case .bayerRAW: return "RAW"
            case .standard, .sample: return "Standard"
            }
        }()
        let shortDecoder: String? = {
            guard viewModel.sourceKind.isRAW, let raw = viewModel.rawDecoderVersion else { return nil }
            let clean = raw.replacingOccurrences(of: ".dng", with: "", options: .caseInsensitive)
            guard !clean.isEmpty else { return nil }
            if viewModel.isAutoRAW9ExportActive, let exp = viewModel.exportRAWDecoderVersion {
                let expClean = exp.replacingOccurrences(of: ".dng", with: "", options: .caseInsensitive)
                if !expClean.isEmpty && expClean != clean {
                    return "RAW \(clean)→\(expClean)"
                }
            }
            return "RAW \(clean)"
        }()

        return HStack(spacing: 4) {
            Text(baseTitle)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .tracking(0.3)
            if let shortDecoder {
                Text("·")
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                    .foregroundStyle(DarkroomTheme.textMuted)
                Text(shortDecoder)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
            }
            Image(systemName: "info.circle")
                .font(.system(size: 10, weight: .regular))
                .foregroundStyle(DarkroomTheme.textMuted)
        }
        .foregroundStyle(DarkroomTheme.textSecondary)
        .padding(.vertical, 4)
    }
}
