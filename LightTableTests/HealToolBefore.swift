import Foundation

extension HealToolModel {
    /// HEAL-UX-d: the tool as it was before the user's 2026-12-10 ruling (the selected spot follows the brush), for the
    /// tests written against it, which still pin that behaviour while the switch exists.
    static func before(preferences: PreferencesStore = .shared) -> HealToolModel {
        let model = HealToolModel(preferences: preferences)
        model.brushEditsSelection = true
        return model
    }
}
