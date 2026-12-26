//
//  HoverMessage.swift
//  LightTable
//
//  UI polish: the loupe's bottom bar shows the help of the control under the pointer as a line of text, instead of one
//  tooltip for the whole bar. A control writes its text on entering and clears it on leaving; the last control entered
//  owns the line, so a late leave from the control just left never clears the one now under the pointer.
//

import Observation

@MainActor
@Observable
final class HoverMessage {
    private(set) var text: String?
    @ObservationIgnored private var owner: String?

    func enter(_ owner: String, _ text: String) {
        self.owner = owner
        self.text = text.isEmpty ? nil : text
    }

    func leave(_ owner: String) {
        guard self.owner == owner else { return }
        self.owner = nil
        text = nil
    }

    /// The text of the control under the pointer changed (a toggle's help, say).
    func update(_ owner: String, _ text: String) {
        guard self.owner == owner else { return }
        self.text = text.isEmpty ? nil : text
    }
}
