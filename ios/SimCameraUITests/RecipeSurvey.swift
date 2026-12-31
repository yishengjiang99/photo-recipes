import XCTest

/// Applies recipes one by one and records a screenshot and the camera state for each. It asserts only that each
/// recipe applies; compare two runs in the gallery to see what a change did. Choose recipes with `--recipes`.
final class RecipeSurvey: SimCameraTestCase {
    /// Each recipe starts from a reset camera.
    func testEachFromReset() throws { try survey(resetting: true) }

    /// Each recipe starts from whatever the one before it left behind.
    func testEachAfterThePrevious() throws { try survey(resetting: false) }

    /// Each recipe is applied in `--scene`, then the light changes to `--scene-after`. Settings that were locked for
    /// the first light show up as a brightness or colour error in the second picture.
    func testLightChangesAfterApplying() throws {
        let after = environment["SIM_SCENE_AFTER"] ?? "indoor"
        try survey(resetting: true, startScene: true) { id in
            try self.send(["scene": after])
            // Recipes wait up to 4 s before they follow a change of light, then meter again.
            try self.settled(for: 6, timeout: 30)
            self.snap("\(id) then \(after)")
        }
    }

    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    private func survey(resetting: Bool, startScene: Bool = false, then next: (String) throws -> Void = { _ in }) throws {
        continueAfterFailure = true
        try launch()
        let list = environment["SIM_RECIPES"]?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } ?? []
        for id in list.isEmpty ? recipes.map(\.id) : list {
            do {
                if startScene { try send(["scene": environment["SIM_SCENE"] ?? "daylight"]) }
                if resetting { try send(["reset": true]) }
                try applyRecipe(id)
                snap(id)
                try next(id)
            } catch {
                XCTFail("\(id): \(error)")
                snap("\(id) failed")
            }
        }
    }
}
