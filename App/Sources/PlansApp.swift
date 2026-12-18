// Plans: a SwiftUI app for Microsoft Project XML plans, built on PlanKit.
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

import SwiftUI

@main
struct PlansApp: App {
    var body: some Scene {
        DocumentGroup(newDocument: PlanDocument()) { file in
            ContentView(document: file.$document)
        }
    }
}
