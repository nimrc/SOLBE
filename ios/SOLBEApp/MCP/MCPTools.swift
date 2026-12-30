import Foundation
import LANMCPServer
import MCP
import Photos
import SpektrafilmCore
import UIKit

/// The MCP tools, each a thin wrapper over what the editor UI already does.
@MainActor
struct MCPTools {
    let viewModel: EditorViewModel
    let tickets: FileTickets

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// A numeric setting `adjust` can change, with the same range as its slider.
    private struct Setting {
        let name: String
        let description: String
        let range: ClosedRange<Double>
        let path: WritableKeyPath<RuntimePhotoParams, Double>
    }

    private static let settings: [Setting] = [
        .init(name: "exposure_ev", description: "Camera exposure in stops; 0 is the metered exposure",
              range: -5...5, path: \.camera.exposureCompensationEV),
        .init(name: "film_gamma", description: "Contrast of the film's density curve; default 1",
              range: 0.4...2, path: \.filmRender.densityCurveGamma),
        .init(name: "grain_size", description: "Grain particle area in µm²; larger is coarser",
              range: 0.01...2, path: \.filmRender.grain.agxParticleAreaUM2),
        .init(name: "halation", description: "Red glow around highlights; default 1",
              range: 0...3, path: \.filmRender.halation.halationAmount),
        .init(name: "diffusion_strength", description: "Strength of diffusion_filter; default 0.5",
              range: 0...2, path: \.camera.diffusionFilter.strength),
        .init(name: "print_exposure", description: "Enlarger exposure; higher makes the print darker. Prints only",
              range: 0.1...4, path: \.enlarger.printExposure),
        .init(name: "paper_contrast", description: "Paper contrast; default 1. Prints only",
              range: 0.4...2, path: \.printRender.densityCurvesMorph.gammaFactor),
        .init(name: "yellow_shift", description: "Enlarger yellow filter shift; positive is bluer. Prints only",
              range: -100...100, path: \.enlarger.yFilterShift),
        .init(name: "magenta_shift", description: "Enlarger magenta filter shift; positive is greener. Prints only",
              range: -100...100, path: \.enlarger.mFilterShift),
    ]

    private static let diffusionFilters = ["none", "black_pro_mist", "pro_mist", "glimmerglass", "cinebloom"]
    private static let filmFormats = [8, 16, 35, 60, 120]

    func makeServer() async -> Server {
        let server = Server(
            name: "solbe", version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0",
            instructions: """
            Edits one photo at a time in SOLBE, a film simulation app on this iPhone. Load a photo with \
            import_photo or request_upload, try film stocks and settings with adjust (it returns a preview), \
            then export_photo. The app must stay open in the foreground.
            """
        )
        await server.addTool(Tool(
            name: "get_state", description: "Current photo, film stock and settings",
            inputSchema: Self.schema([:]), annotations: [.readOnly]
        )) { _, _ in try await .text(state()) }
        await server.addTool(Tool(
            name: "list_stocks", description: "Film stocks and print papers, with the ids adjust takes",
            inputSchema: Self.schema([:]), annotations: [.readOnly]
        )) { _, _ in try await .text(stocks()) }
        await server.addTool(Tool(
            name: "import_photo",
            description: "Open a photo from the iPhone's library, newest first, screenshots skipped. The first call asks for permission on the phone.",
            inputSchema: Self.schema([
                "offset": ["type": "integer", "minimum": 0, "description": "0 (default) is the newest photo, 1 the one before"],
            ])
        )) { arguments, _ in try await importPhoto(arguments) }
        await server.addTool(Tool(
            name: "request_upload",
            description: "Get a one-time URL to open a local file (DNG, HEIC, JPEG, PNG, TIFF). Send it with: curl -T <file> <url>",
            inputSchema: Self.schema([
                "extension": ["type": "string", "description": "The file's extension, such as dng or jpg"],
            ], required: ["extension"])
        )) { arguments, context in try await requestUpload(arguments, context) }
        await server.addTool(Tool(
            name: "adjust",
            description: "Change film, print and look settings, then return the new preview. Omitted settings keep their value.",
            inputSchema: Self.adjustSchema
        )) { arguments, _ in try await adjust(arguments) }
        await server.addTool(Tool(
            name: "get_preview", description: "The current preview as a JPEG",
            inputSchema: Self.schema([
                "max_edge": ["type": "integer", "minimum": 256, "maximum": 2560, "description": "Long edge in pixels; default 1024"],
            ]), annotations: [.readOnly]
        )) { arguments, _ in try await preview(maxEdge: arguments["max_edge"]?.numberValue ?? 1024) }
        await server.addTool(Tool(
            name: "reset", description: "Restore every setting to its default and return the new preview",
            inputSchema: Self.schema([:])
        )) { _, _ in try await reset() }
        await server.addTool(Tool(
            name: "export_photo",
            description: "Render at full resolution. Saves to the iPhone's photo library, or returns a URL to fetch with curl -O.",
            inputSchema: Self.schema([
                "destination": ["type": "string", "enum": ["photos", "download"], "description": "Default photos"],
                "format": ["type": "string", "enum": .array(ExportFormat.allCases.map { .string($0.rawValue) }), "description": "Default jpeg"],
            ])
        )) { arguments, context in try await export(arguments, context) }
        return server
    }

    // MARK: - Schemas

    private static func schema(_ properties: [String: Value], required: [String] = []) -> Value {
        ["type": "object", "properties": .object(properties), "required": .array(required.map { .string($0) }),
         "additionalProperties": false]
    }

    private static var adjustSchema: Value {
        func choice(_ values: [String], _ description: String) -> Value {
            ["type": "string", "enum": .array(values.map { .string($0) }), "description": .string(description)]
        }
        var properties: [String: Value] = [
            "film": ["type": "string", "description": "Film stock id from list_stocks, or none to turn film simulation off"],
            "print": ["type": "string", "description": "Print paper id from list_stocks"],
            "digital_scan": ["type": "boolean", "description": "Scan the negative directly instead of printing it"],
            "scanner": choice(ScannerModel.allCases.map(\.rawValue), "Scanner profile"),
            "film_format": ["type": "integer", "enum": .array(filmFormats.map { .int($0) }),
                            "description": "Film width in mm; smaller shows more grain"],
            "aspect_ratio": choice(FilmAspectRatio.allCases.map(\.rawValue), "Crop"),
            "grain": ["type": "boolean", "description": "Film grain on or off"],
            "diffusion_filter": choice(diffusionFilters, "Diffusion filter on the camera lens"),
        ]
        for setting in settings {
            properties[setting.name] = [
                "type": "number", "minimum": .double(setting.range.lowerBound),
                "maximum": .double(setting.range.upperBound), "description": .string(setting.description),
            ]
        }
        return schema(properties)
    }

    // MARK: - Reading

    private func state() throws -> String {
        let params = viewModel.params
        var settings: [String: Value] = [
            "film": .string(viewModel.bypassFilmSimulation ? "none" : params.film.info.stock),
            "print": .string(params.print.info.stock),
            "digital_scan": .bool(params.io.scanFilm),
            "scanner": params.scanner.isBypassed ? .null : .string(params.scanner.scannerModel.rawValue),
            "film_format": .double(params.camera.filmFormatMM),
            "aspect_ratio": params.io.filmAspectRatio.map { .string($0.rawValue) } ?? .null,
            "grain": .bool(params.filmRender.grain.active),
            "diffusion_filter": .string(params.camera.diffusionFilter.active ? params.camera.diffusionFilter.filterFamily : "none"),
        ]
        for setting in Self.settings { settings[setting.name] = .double(params[keyPath: setting.path]) }
        let photo: Value = viewModel.activeSource == nil ? .null : [
            "width": .int(viewModel.nativeWidth), "height": .int(viewModel.nativeHeight),
            "raw": .bool(viewModel.sourceKind.isRAW),
        ]
        return try Self.json(["photo": photo, "settings": .object(settings), "exporting": .bool(viewModel.isExporting)])
    }

    private func stocks() throws -> String {
        func list(_ summaries: [ProfileSummary]) -> Value {
            .array(summaries.map {
                ["id": .string($0.stock), "name": .string($0.name), "kind": .string($0.category.displayTitle)]
            })
        }
        let repository = ProfileRepository.shared
        return try Self.json(["films": list(repository.filmSummaries), "prints": list(repository.printSummaries)])
    }

    private func preview(maxEdge: Double = 1024) async throws -> CallTool.Result {
        await viewModel.previewSettled()
        if let message = viewModel.errorMessage {
            viewModel.errorMessage = nil
            throw Failure(message)
        }
        guard viewModel.activeSource != nil else { throw EditorError.noImageLoaded }
        guard let image = viewModel.renderedUIImage else { throw Failure("The preview is not ready") }
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let scale = min(1, min(max(maxEdge, 256), 2560) / max(pixels.width, pixels.height))
        let size = CGSize(width: (pixels.width * scale).rounded(), height: (pixels.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let jpeg = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return [.image(jpeg, mimeType: "image/jpeg"), .text(try state())]
    }

    // MARK: - Importing

    private func importPhoto(_ arguments: [String: Value]) async throws -> CallTool.Result {
        try requireIdle()
        let offset = max(0, arguments["offset"]?.intValue ?? 0)
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            throw Failure("Photo library access is off. Turn it on in Settings > Apps > SOLBE > Photos.")
        }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        // A `mediaSubtypes` predicate also drops ordinary JPEGs, so screenshots are skipped here.
        var remaining = offset
        var match: PHAsset?
        PHAsset.fetchAssets(with: .image, options: options).enumerateObjects { asset, _, stop in
            if asset.mediaSubtypes.contains(.photoScreenshot) { return }
            if remaining == 0 {
                match = asset
                stop.pointee = true
            }
            remaining -= 1
        }
        guard let match else { throw Failure("There is no photo at offset \(offset)") }
        try await open(try await Self.stage(match))
        return try await preview()
    }

    /// Copies the asset's RAW if it has one, otherwise its edited or original image.
    private nonisolated static func stage(_ asset: PHAsset) async throws -> URL {
        if let raw = await EditorViewModel.fetchPairedRAW(localIdentifier: asset.localIdentifier) { return raw }
        let resources = PHAssetResource.assetResources(for: asset)
        guard let resource = resources.first(where: { $0.type == .fullSizePhoto })
            ?? resources.first(where: { $0.type == .photo }) else { throw EditorError.photoDataUnavailable }
        let url = ImportStagingStore.makeStagingURL(extension: (resource.originalFilename as NSString).pathExtension)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        try await PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options)
        return url
    }

    private func requestUpload(_ arguments: [String: Value], _ context: Server.HandlerContext) async throws -> CallTool.Result {
        try requireIdle()
        guard let ext = arguments["extension"]?.stringValue?.lowercased(),
              ext.wholeMatch(of: /[a-z0-9]{2,5}/) != nil else {
            throw Failure("extension must be a file extension such as dng or jpg")
        }
        let path = await tickets.uploadPath(to: ImportStagingStore.makeStagingURL(extension: ext)) { url in
            try await open(url)
            return try await state()
        }
        return .text("curl -T <file> \(try Self.url(path, context))")
    }

    private func open(_ staged: URL) async throws {
        do {
            try requireIdle()
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
        let previous = viewModel.committedSourceID
        viewModel.errorMessage = nil
        await viewModel.loadImage(from: .fileURL(staged), isSample: false, generation: viewModel.beginLoad())
        guard viewModel.committedSourceID != previous else {
            defer { viewModel.errorMessage = nil }
            throw Failure(viewModel.errorMessage ?? "The import was replaced by another one")
        }
    }

    // MARK: - Editing

    private func adjust(_ arguments: [String: Value]) async throws -> CallTool.Result {
        try requireIdle()
        guard viewModel.activeSource != nil else { throw EditorError.noImageLoaded }
        // Validate everything first so a bad argument changes nothing.
        let edit = try Edit(arguments)
        let film = edit.film.flatMap { ProfileRepository.shared.profileIfPresent(named: $0) } ?? viewModel.params.film
        if edit.digitalScan == false, film.isPositive { throw Failure("Slide film is always scanned directly") }
        viewModel.errorMessage = nil
        if let stock = edit.film { viewModel.selectedFilmStock = stock }
        if let print = edit.print { viewModel.selectedPrintStock = print }
        var params = viewModel.params
        if let scan = edit.digitalScan { params.setDigitalScan(scan) }
        if let scanner = edit.scanner { params.scanner.applyProfileDefaults(for: scanner) }
        if let format = edit.filmFormat { params.camera.filmFormatMM = format }
        if let ratio = edit.aspectRatio { params.io.filmAspectRatio = ratio }
        if let grain = edit.grain { params.filmRender.grain.active = grain }
        if let filter = edit.diffusionFilter {
            params.camera.diffusionFilter.active = filter != "none"
            if filter != "none" { params.camera.diffusionFilter.filterFamily = filter }
        }
        for (path, value) in edit.numbers { params[keyPath: path] = value }
        viewModel.params = params
        return try await preview()
    }

    private struct Edit {
        var film: String?
        var print: String?
        var digitalScan: Bool?
        var scanner: ScannerModel?
        var filmFormat: Double?
        var aspectRatio: FilmAspectRatio?
        var grain: Bool?
        var diffusionFilter: String?
        var numbers: [(WritableKeyPath<RuntimePhotoParams, Double>, Double)] = []

        @MainActor
        init(_ arguments: [String: Value]) throws {
            func require<T>(_ value: T?, _ name: String) throws -> T {
                guard let value else { throw Failure("Invalid value for \(name): \(arguments[name] ?? .null)") }
                return value
            }
            let repository = ProfileRepository.shared
            for (name, value) in arguments {
                switch name {
                case "film":
                    film = try require(value.stringValue.flatMap { id in
                        id == "none" ? EditorViewModel.bypassFilmStockID
                            : repository.filmSummaries.first { $0.stock == id }?.stock
                    }, name)
                case "print":
                    print = try require(repository.printSummaries.first { $0.stock == value.stringValue }?.stock, name)
                case "digital_scan": digitalScan = try require(value.boolValue, name)
                case "scanner": scanner = try require(value.stringValue.flatMap(ScannerModel.init), name)
                case "film_format":
                    filmFormat = try require(value.numberValue.flatMap { mm in
                        MCPTools.filmFormats.contains { Double($0) == mm } ? mm : nil
                    }, name)
                case "aspect_ratio": aspectRatio = try require(value.stringValue.flatMap(FilmAspectRatio.init), name)
                case "grain": grain = try require(value.boolValue, name)
                case "diffusion_filter":
                    diffusionFilter = try require(value.stringValue.flatMap {
                        MCPTools.diffusionFilters.contains($0) ? $0 : nil
                    }, name)
                default:
                    guard let setting = MCPTools.settings.first(where: { $0.name == name }) else {
                        throw Failure("Unknown setting: \(name)")
                    }
                    guard let number = value.numberValue, setting.range.contains(number) else {
                        throw Failure("\(name) must be a number from \(setting.range.lowerBound) to \(setting.range.upperBound)")
                    }
                    numbers.append((setting.path, number))
                }
            }
        }
    }

    private func reset() async throws -> CallTool.Result {
        try requireIdle()
        viewModel.errorMessage = nil
        viewModel.resetParameters()
        return try await preview()
    }

    // MARK: - Exporting

    private func export(_ arguments: [String: Value], _ context: Server.HandlerContext) async throws -> CallTool.Result {
        try requireIdle()
        guard viewModel.activeSource != nil else { throw EditorError.noImageLoaded }
        guard let format = ExportFormat(rawValue: arguments["format"]?.stringValue ?? ExportFormat.jpeg.rawValue) else {
            throw Failure("Unknown format")
        }
        let destination = arguments["destination"]?.stringValue ?? "photos"
        guard ["photos", "download"].contains(destination) else { throw Failure("Unknown destination") }
        await viewModel.previewSettled()
        let defaults = UserDefaults.standard
        let colorSpace = ExportColorSpace(rawValue: viewModel.params.io.outputColorSpace) ?? .sRGB
        let quality = defaults.object(forKey: ExportPreferenceKeys.quality) as? Double ?? 0.95
        let downscale = defaults.bool(forKey: ExportPreferenceKeys.autoDownscaleHighRes)
        let memorySafety = defaults.bool(forKey: ExportPreferenceKeys.memorySafetyGuard)

        let files = try await runExport { () -> [URL] in
            if destination == "download" {
                return try await viewModel.exportToTemporaryFile(
                    format: format, colorSpace: colorSpace, quality: quality,
                    autoDownscaleHighRes: downscale, memorySafetyEnabled: memorySafety
                )
            }
            try await viewModel.exportAndSaveToPhotos(
                format: format, colorSpace: colorSpace, quality: quality,
                autoDownscaleHighRes: downscale, memorySafetyEnabled: memorySafety
            )
            return []
        }
        let notice = viewModel.lastExportNotice.map { "\n\($0)" } ?? ""
        guard let file = files.first else { return .text("Saved to Photos" + notice) }
        return .text("curl -O \(try Self.url(await tickets.downloadPath(for: file), context))" + notice)
    }

    /// Runs the export as the editor's own task, so the export sheet can show and cancel it.
    private func runExport<T: Sendable>(_ body: @escaping @MainActor () async throws -> T) async throws -> T {
        guard !viewModel.isExporting, viewModel.exportTask == nil else { throw EditorError.exportAlreadyRunning }
        return try await withCheckedThrowingContinuation { continuation in
            viewModel.beginExport {
                do {
                    continuation.resume(returning: try await body())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Helpers

    private func requireIdle() throws {
        guard !viewModel.isExporting else { throw EditorError.exportAlreadyRunning }
    }

    /// Builds the URL on the host the client itself connected to.
    private static func url(_ path: String, _ context: Server.HandlerContext) throws -> String {
        guard let host = context.httpRequest?.value(forHeader: "Host") else { throw Failure("Missing Host header") }
        return "http://\(host)\(path)"
    }

    private static func json(_ value: Value) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}

extension EditorViewModel {
    /// Waits until no decode or render is pending. Each one can start another, so check again after waiting.
    func previewSettled() async {
        while true {
            let decode = decodeTask
            let render = renderTask
            await decode?.value
            await render?.value
            if decode == decodeTask, render == renderTask { return }
        }
    }
}
