import XCTest

/// Applies recipes one by one and records a screenshot and the camera state for each. It asserts only that each
/// recipe applies; compare two runs in the gallery to see what a change did. Choose recipes with `--recipes`.
final class RecipeSurvey: SimCameraTestCase {
    /// Each recipe starts from a reset camera.
    func testEachFromReset() throws { try survey(resetting: true) }

    /// Each recipe starts from whatever the one before it left behind.
    func testEachAfterThePrevious() throws { try survey(resetting: false) }

    private func survey(resetting: Bool) throws {
        continueAfterFailure = true
        try launch()
        let list = ProcessInfo.processInfo.environment["SIM_RECIPES"]?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } ?? []
        for id in list.isEmpty ? recipes.map(\.id) : list {
            do {
                if resetting { try send(["reset": true]) }
                try applyRecipe(id)
            } catch {
                XCTFail("\(id): \(error)")
            }
            snap(id)
        }
    }
}
