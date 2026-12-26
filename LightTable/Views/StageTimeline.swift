//
//  StageTimeline.swift
//  LightTable
//
//  STAGE1: the thin column beside the icon-only sidebar on a photoshoot's screen: one row per stage
//  (PhotoshootStages.all) with its one-line count and a done dot, joined by a line. A click only chooses the stage;
//  the photoshoot's screen shows the closest view it already has. Today's colours only.
//

import SwiftUI

struct StageTimeline: View {
    let facts: PhotoshootFacts
    let selected: String?
    /// 207-B: the height of the photoshoot's header above the photo panel; the titles start level with the panel.
    var topInset: CGFloat = 0
    /// 211-D: set in the editor and Decision mode, where the panel is a drawer: its header carries the icon and the close chevron.
    var drawer: TimelineDrawer?
    var toggleDrawer: () -> Void = {}
    let choose: (StageDefinition) -> Void

    var body: some View {
        let last = PhotoshootStages.all.last?.id
        let first = PhotoshootStages.all.first?.id
        VStack(alignment: .leading, spacing: 0) {
            if let drawer {
                TimelineDrawerHandle(drawer: drawer, action: toggleDrawer).padding(.bottom, 6)
            }
            ForEach(PhotoshootStages.all) { stage in
                StageRow(stage: stage, done: stage.done(facts), count: stage.count(facts), selected: stage.id == selected,
                         first: stage.id == first, last: stage.id == last) { choose(stage) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.top, topInset + 10)
        .frame(width: PhotoshootStages.width)
        .frame(maxHeight: .infinity)
        .background(Theme.sidebar)
        .navigationTag("photoshoot.stages")
    }
}

private struct StageRow: View {
    let stage: StageDefinition
    let done: Bool
    let count: String
    let selected: Bool
    let first: Bool
    let last: Bool
    let action: () -> Void

    static let dot: CGFloat = 9
    static let inset: CGFloat = 6
    static let rowPad: CGFloat = 6
    /// From the row's top to the dot's centre: half a 14 point title line below the row's padding.
    static let dotCentre: CGFloat = rowPad + 9

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 8) {
                Circle()
                    .fill(done ? Theme.accent : Theme.sidebar)
                    .overlay(Circle().strokeBorder(done || selected ? Theme.accent : Color.primary.opacity(0.35), lineWidth: 1.5))
                    .frame(width: Self.dot, height: Self.dot)
                    .padding(.top, Self.dotCentre - Self.rowPad - Self.dot / 2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(stage.label)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(selected ? 0.95 : 0.8))
                    Text(count)
                        .font(.system(size: 11, weight: .light).monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Self.inset)
            .padding(.vertical, Self.rowPad)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(QuietButtonStyle(selected: selected))
        // The line joining the dots runs dot to dot, so it ends at the last one (Vault).
        .background(alignment: .topLeading) {
            Rectangle().fill(Theme.hairline).frame(width: 1)
                .frame(height: last ? Self.dotCentre : nil)
                .padding(.top, first ? Self.dotCentre : 0)
                .padding(.leading, Self.inset + Self.dot / 2)
                .frame(maxHeight: last ? Self.dotCentre : .infinity, alignment: .top)
                .accessibilityHidden(true)
        }
        .help("\(stage.label): \(stage.help)\(done ? " (done)" : "")")
        .accessibilityLabel(stage.label)
        .accessibilityValue("\(count.replacingOccurrences(of: "\n", with: ", "))\(done ? ", done" : "")")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .navigationTag("photoshoot.stage.\(stage.id)")
    }
}

/// 211-D: small outlined circles joined by a vertical line, in the sidebar's own greys.
struct TimelineIcon: View {
    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<3, id: \.self) { index in
                Circle().strokeBorder(Color.primary.opacity(0.6), lineWidth: 1.2).frame(width: 6, height: 6)
                if index < 2 { Rectangle().fill(Color.primary.opacity(0.4)).frame(width: 1, height: 5) }
            }
        }
        .accessibilityHidden(true)
    }
}

/// 211-D: the icon with the chevron below it; one click opens or closes the drawer.
struct TimelineDrawerHandle: View {
    let drawer: TimelineDrawer
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                TimelineIcon()
                Image(systemName: drawer.chevron).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(drawer.help)
        .accessibilityLabel(drawer.help)
        .navigationTag("photoshoot.stages.drawer")
    }
}

/// 211-D: the closed drawer, a narrow strip with only the handle.
struct TimelineStrip: View {
    let drawer: TimelineDrawer
    let toggle: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            TimelineDrawerHandle(drawer: drawer, action: toggle).padding(.top, 12)
            Spacer(minLength: 0)
        }
        .frame(width: TimelineDrawer.stripWidth)
        .frame(maxHeight: .infinity)
        .background(Theme.sidebar)
    }
}
