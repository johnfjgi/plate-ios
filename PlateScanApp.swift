import SwiftUI

@main
struct PlateScanApp: App {
    @StateObject private var scanner = Scanner()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(scanner)
                .preferredColorScheme(.dark)
        }
    }
}
