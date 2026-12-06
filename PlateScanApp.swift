import SwiftUI

@main
struct PlateScanApp: App {
    @StateObject private var scanner = Scanner()
    @StateObject private var store = ReportStore()
    @StateObject private var locator = Locator()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(scanner)
                .environmentObject(store)
                .environmentObject(locator)
                .preferredColorScheme(.dark)
        }
    }
}
