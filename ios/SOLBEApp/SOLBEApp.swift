import SwiftUI

@main
struct SOLBEApp: App {
    @State private var viewModel: EditorViewModel
    @State private var mcp: MCPController

    init() {
        let viewModel = EditorViewModel()
        _viewModel = State(initialValue: viewModel)
        _mcp = State(initialValue: MCPController(viewModel: viewModel))
    }

    var body: some Scene {
        WindowGroup {
            DarkroomRootView(viewModel: viewModel, mcp: mcp)
                .preferredColorScheme(.dark)
                .tint(DarkroomTheme.accent)
        }
    }
}
