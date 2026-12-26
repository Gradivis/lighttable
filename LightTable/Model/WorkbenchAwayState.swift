import Foundation

/// What the banner for a photoshoot whose RAW Workbench is not connected shows. The view is
/// LightTable/Views/WorkbenchAwayBanner.swift; the decision lives here so the tests can reach it.
enum WorkbenchAwayState: Equatable {
    case hidden
    case noneChosen
    case chosen(URL)

    static func of(away: Bool, demo: Bool, chosen: URL?) -> WorkbenchAwayState {
        guard away, !demo else { return .hidden }
        return chosen.map(WorkbenchAwayState.chosen) ?? .noneChosen
    }
}
