//
//  NavigatorPanel.swift
//  LightTable
//
//  NAV1: the Navigator, a dockable panel (DockSidebar.swift) with the whole photo as the loupe shows it now (the loupe's own
//  picture, edits included, so nothing is rendered here) and a rectangle over the part the view is zoomed to. A click or a
//  drag in the picture moves the view there; the row under it asks the loupe for Fit, Fill, 100% or a typed level. The
//  loupe does the zooming (LoupeZoom); this view only reads what it published and sends asks. Logic: NavigatorModel.swift.
//

import LightTableKit
import SwiftUI


struct NavigatorPanel: View {
    /// What the loupe published for the photo on screen; nil while there is none.
    let info: LoupeNavigatorInfo?
    let readout: LoupeZoom.Readout
    @Binding var typing: String?
    let ask: (LoupeZoomAsk) -> Void
    /// PUBLIC-BLUR: the picture is blurred (the region box and the zoom still work).
    var hidden = false

    private static let typingID = "navigator.zoom"
    @State private var grab: CGSize?
    @State private var entry = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(spacing: 6) {
            picture
            zoomRow
        }
    }

    private var picture: some View {
        GeometryReader { geometry in
            if let info {
                let rect = NavigatorModel.imageRect(image: info.image.size, in: geometry.size)
                let region = info.region
                ZStack(alignment: .topLeading) {
                    Image(nsImage: info.image).resizable().interpolation(.high)
                        .frame(width: rect.width, height: rect.height)
                        .publicBlur(hidden: hidden)
                        .offset(x: rect.minX, y: rect.minY)
                    Rectangle().fill(Color.accentColor.opacity(0.14))
                        .overlay(Rectangle().strokeBorder(Color.accentColor, lineWidth: 1.5))
                        .frame(width: region.width * rect.width, height: region.height * rect.height)
                        .offset(x: rect.minX + region.minX * rect.width, y: rect.minY + region.minY * rect.height)
                        .allowsHitTesting(false)
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { drag in move(to: drag.location, rect: rect, info: info) }
                    .onEnded { _ in grab = nil })
                .pointerStyle(info.zoom.zoomed ? .grabIdle : .default)
                .hoverMessage(NavigatorWords.pictureHelp)
                .accessibilityLabel(NavigatorWords.pictureHelp)
            } else {
                Text(NavigatorWords.empty).font(.system(size: 11)).foregroundStyle(.white.opacity(0.4))
                    .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
        .frame(minHeight: 40)
    }

    private func move(to point: CGPoint, rect: CGRect, info: LoupeNavigatorInfo) {
        guard info.zoom.zoomed else { return }
        let spot = NavigatorModel.normalized(point, in: rect)
        let held = grab ?? NavigatorModel.grab(at: spot, region: info.region)
        grab = held
        ask(.focus(NavigatorModel.focus(at: spot, grab: held)))
    }

    private var zoomRow: some View {
        HStack(spacing: 4) {
            button(NavigatorWords.fit, help: NavigatorWords.fitHelp) { ask(.fit) }
            button(NavigatorWords.fill, help: NavigatorWords.fillHelp) { ask(.fill) }
            button(NavigatorWords.oneToOne, help: NavigatorWords.oneToOneHelp) { ask(.oneToOne) }
            TextField("", text: $entry)
                .textFieldStyle(.plain)
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .multilineTextAlignment(.trailing)
                .padding(.horizontal, 4)
                .frame(minWidth: 36, maxWidth: .infinity)
                .frame(height: 20)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                .focused($fieldFocused)
                .onSubmit(commit)
                .onChange(of: readout.text, initial: true) { _, text in if !fieldFocused { entry = text } }
                .onChange(of: fieldFocused) { _, focused in
                    typing = focused ? Self.typingID : (typing == Self.typingID ? nil : typing)
                    if !focused { entry = readout.text }
                }
                .hoverMessage(NavigatorWords.levelHelp)
                .accessibilityLabel(NavigatorWords.levelHelp)
        }
        .disabled(info == nil)
    }

    private func button(_ title: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 10, weight: .medium)).lineLimit(1)
                .padding(.horizontal, 5).frame(height: 20)
                .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .disabled(info == nil || (!readout.canZoom && title != NavigatorWords.fit))
        .hoverMessage(help)
        .accessibilityLabel(help)
    }

    private func commit() {
        if let info, let typed = NavigatorModel.entry(entry) { ask(NavigatorModel.ask(for: typed, info: info)) }
        entry = readout.text
        fieldFocused = false
    }
}
