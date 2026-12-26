//
//  LightroomLayout.swift
//  LightTable
//
//  Dock slice: the editing panel's controls in Lightroom Classic's Develop panels, in its order and
//  with its names, so there is little to learn. Every control is placed by its catalogue id in the table below, never
//  guessed at runtime. A control the table does not place goes into a last Other panel, so nothing is lost; a placed id
//  the live catalogue does not list is skipped; a Lightroom control with no counterpart here is simply not shown.
//

import LightTableKit

enum LightroomLayout {
    /// A small heading inside a panel; an empty title shows no heading.
    struct Group: Equatable {
        var title: String
        var ids: [String]
        /// Stable favourite key, `panelID/slug` (see `keyed`); empty only for a group built outside the table.
        var key = ""
    }

    struct Panel: Equatable, Identifiable {
        var id: String
        var title: String
        var groups: [Group]

        /// The panel's own favourite key is its id; starring it stars every group in it.
        var groupKeys: [String] { groups.map(\.key) }
        var ids: [String] { groups.flatMap(\.ids) }
    }

    static let otherID = "other"
    static let otherTitle = "Other"

    private static func colours(_ prefix: String, _ suffix: String) -> [String] {
        ["red", "orange", "yellow", "green", "aqua", "blue", "purple", "magenta"].map { "\(prefix).\($0)\(suffix)" }
    }

    static let favouritesID = "favourites"
    static let favouritesTitle = "Favourites"

    /// The key of a group: the panel's id and the title's slug, or for a headingless group its place in the table and its
    /// first control (so reordering the table is noticed by the tests that pin the keys).
    private static func keyed(_ panel: Panel) -> Panel {
        var panel = panel
        for index in panel.groups.indices {
            let group = panel.groups[index]
            if !group.key.isEmpty { continue }
            let slug = group.title.isEmpty ? "group\(index)-\(group.ids.first ?? "empty")" : slug(group.title)
            panel.groups[index].key = "\(panel.id)/\(slug)"
        }
        return panel
    }

    private static func slug(_ title: String) -> String {
        title.lowercased().split { !($0.isLetter || $0.isNumber) }.joined(separator: "-")
    }

    /// Lightroom Classic's Develop panels, top to bottom.
    static let table: [Panel] = rawTable.map(keyed)

    private static let rawTable: [Panel] = [
        // used often, so at the very top. The interactive crop tool is a later slice (crop is hand-built);
        // its place is this panel, with the numeric controls the catalogue has.
        Panel(id: "crop", title: "Crop", groups: [
            Group(title: "Straighten", ids: ["crop.angle"]),
        ]),
        Panel(id: "basic", title: "Basic", groups: [
            // (option A): Tone first. Profile's amount lives in Presets only.
            Group(title: "Tone", ids: ["light.exposure", "light.contrast", "light.highlights", "light.shadows", "light.whites", "light.blacks"]),
            Group(title: "White Balance", ids: ["wb.temp", "wb.tint"]),
            Group(title: "Presence", ids: ["effects.texture", "effects.clarity", "effects.dehaze", "color.vibrance", "color.saturation"]),
            // Denoise directly below the normal editing tools, its own sub-group, not down in Detail.
            // DN2 (2026-12-03): Neural Denoise and Classic Denoise, under one Denoise heading; the key stays the old one so a
            // starred or moved group is kept.
            Group(title: DenoiseWords.group, ids: [DenoiseWords.classicID], key: classicDenoiseKey),
        ]),
        // Detail sits directly under Basic.
        Panel(id: "detail", title: "Detail", groups: [
            Group(title: "Sharpening", ids: ["detail.sharpenAmount", "detail.sharpenRadius", "detail.sharpenDetail", "detail.sharpenMasking"]),
            Group(title: "Noise Reduction", ids: ["detail.nrLuminance", "detail.nrDetail", "detail.nrContrast", "detail.nrColor",
                                                  "detail.nrColorDetail", "detail.nrColorSmoothness"]),
            // Grain lives at the bottom of Detail. G1d: named Classic Grain, with Film Grain drawn above
            // it; the key stays the old one so a starred or moved group is kept.
            Group(title: FilmGrainWords.classic, ids: ["grain.amount", "grain.size", "grain.roughness"], key: classicGrainKey),
        ]),
        Panel(id: "toneCurve", title: "Tone Curve", groups: [
            Group(title: "Region", ids: ["curve.highlights", "curve.lights", "curve.darks", "curve.shadows"]),
            Group(title: "Split Points", ids: ["curve.splitShadows", "curve.splitMid", "curve.splitHighlights"]),
            Group(title: "", ids: ["curve.refineSaturation"]),
        ]),
        Panel(id: "colorMixer", title: "Color Mixer", groups: [
            Group(title: "Hue", ids: colours("mixer", ".hue")),
            Group(title: "Saturation", ids: colours("mixer", ".sat")),
            Group(title: "Luminance", ids: colours("mixer", ".lum")),
            Group(title: "B&W Mix", ids: colours("bw", "")),
        ]),
        Panel(id: "colorGrading", title: "Color Grading", groups: [
            Group(title: "Shadows", ids: ["grading.shadows.hue", "grading.shadows.sat", "grading.shadows.lum"]),
            Group(title: "Midtones", ids: ["grading.midtones.hue", "grading.midtones.sat", "grading.midtones.lum"]),
            Group(title: "Highlights", ids: ["grading.highlights.hue", "grading.highlights.sat", "grading.highlights.lum"]),
            Group(title: "Global", ids: ["grading.global.hue", "grading.global.sat", "grading.global.lum"]),
            Group(title: "", ids: ["grading.blending", "grading.balance"]),
        ]),
        Panel(id: "lensCorrections", title: "Lens Corrections", groups: [
            Group(title: "Profile", ids: ["optics.profileDistortion", "optics.profileVignetting"]),
            Group(title: "Chromatic Aberration", ids: ["optics.caRed", "optics.caBlue"]),
            Group(title: "Distortion", ids: ["optics.distortion"]),
            // DF1: the engine's AI Defringe Amount; its switch and model line sit above it (EditInspector).
            Group(title: aiDefringeTitle, ids: [AIDefringe.amountID]),
            Group(title: "Defringe", ids: ["optics.defringePurple", "optics.defringePurpleHueLo", "optics.defringePurpleHueHi",
                                           "optics.defringeGreen", "optics.defringeGreenHueLo", "optics.defringeGreenHueHi"]),
            Group(title: "Lens Vignetting", ids: ["optics.vignetting", "optics.vignettingMidpoint"]),
        ]),
        Panel(id: "lensBlur", title: "Lens Blur", groups: [
            Group(title: "", ids: ["lensBlur.amount", "lensBlur.boost", "lensBlur.transition"]),
        ]),
        Panel(id: "transform", title: "Transform", groups: [
            Group(title: "", ids: ["geometry.vertical", "geometry.horizontal", "geometry.rotate", "geometry.aspect", "geometry.scale",
                                   "geometry.offsetX", "geometry.offsetY"]),
        ]),
        Panel(id: "effects", title: "Effects", groups: [
            Group(title: "Post-Crop Vignetting", ids: ["vignette.amount", "vignette.midpoint", "vignette.roundness", "vignette.feather",
                                                       "vignette.highlights"]),
        ]),
        Panel(id: "calibration", title: "Calibration", groups: [
            Group(title: "Shadows", ids: ["calibration.shadowsTint"]),
            Group(title: "Red Primary", ids: ["calibration.redHue", "calibration.redSat"]),
            Group(title: "Green Primary", ids: ["calibration.greenHue", "calibration.greenSat"]),
            Group(title: "Blue Primary", ids: ["calibration.blueHue", "calibration.blueSat"]),
        ]),
    ]

    /// Controls drawn outside the panels (Profile's amount sits on the Presets box's Profile row), kept out of Other.
    static let shownElsewhere: Set<String> = ["profile.amount"]

    /// Controls never drawn, in no panel and not in Other. HDR-HIDE: the engine ignores `hdr.*` until
    /// `hdr.enabled` is on, which LightTable has no switch for, so the sliders did nothing. Values in a photo stay as they are.
    static func isHidden(_ id: String) -> Bool { id.hasPrefix("hdr.") }

    /// DN2: Basic's Classic Denoise group, with the Neural Denoise row above it.
    static let classicDenoiseKey = "basic/denoise"

    /// G1d: Detail's Classic Grain group, with the Film Grain row above it.
    static let classicGrainKey = "detail/grain"

    /// DF1: the Lens Corrections group that holds AI Defringe's switch and Amount.
    static let aiDefringeTitle = AIDefringeWords.title

    /// The panels for this catalogue: the table's ids it lists, empty groups and panels dropped, then Other with every
    /// control the table does not place, in the catalogue's order.
    static func panels(for catalogue: ControlCatalogue) -> [Panel] {
        var panels: [Panel] = table.compactMap { panel in
            let groups = panel.groups.compactMap { group -> Group? in
                let ids = group.ids.filter { catalogue[$0] != nil }
                return ids.isEmpty ? nil : Group(title: group.title, ids: ids, key: group.key)
            }
            return groups.isEmpty ? nil : Panel(id: panel.id, title: panel.title, groups: groups)
        }
        let placed = Set(table.flatMap(\.ids)).union(shownElsewhere)
        let rest = catalogue.controls.map(\.id).filter { !placed.contains($0) && !isHidden($0) }
        if !rest.isEmpty { panels.append(Panel(id: otherID, title: otherTitle, groups: [Group(title: "", ids: rest, key: "\(otherID)/all")])) }
        return panels
    }

    /// Whether a section's Reset has anything to do: a control off its default, or (Crop only) a crop rectangle in the document.
    static func hasEditsToReset(panelID: String, controlsChanged: Bool, document: String?) -> Bool {
        controlsChanged || (panelID == "crop" && !CropFrame.isUncropped(document))
            || (panelID == "toneCurve" && ToneCurve.hasEdits(document))
    }

    /// Whether a section's Reset also clears the point curves, which live in the document, not the controls (Tone Curve only).
    static func clearsPointCurves(panelID: String) -> Bool {
        panelID == "toneCurve"
    }

    /// Whether a section's Reset also clears the crop rectangle, which lives outside the section's controls (Crop only).
    static func clearsCrop(panelID: String) -> Bool {
        panelID == "crop"
    }

    /// What `typing` holds for a row's number. A starred control has two rows, so the Favourites copy gets its own id and
    /// clicking one number opens one text field, not both. nil (the control's id) everywhere else.
    static func typingID(_ controlID: String, panel: String, inFavourites: Bool) -> String? {
        inFavourites ? "\(panel)/\(controlID)" : nil
    }

    /// The synthetic Favourites panel: the starred groups that exist in these panels, in the order of `keys`, each headed
    /// with its home panel and title (a headingless group by its panel alone). Unknown keys are skipped; nil when none remain.
    static func favouritesPanel(keys: [String], in panels: [Panel]) -> Panel? {
        var homes: [String: Group] = [:]
        for panel in panels {
            for group in panel.groups {
                homes[group.key] = Group(title: group.title.isEmpty ? panel.title : "\(panel.title): \(group.title)",
                                         ids: group.ids, key: group.key)
            }
        }
        var seen = Set<String>()
        let groups = keys.compactMap { key in seen.insert(key).inserted ? homes[key] : nil }
        return groups.isEmpty ? nil : Panel(id: favouritesID, title: favouritesTitle, groups: groups)
    }

    /// Every heading the panel can show, for the vocabulary check.
    static var words: [String] { table.flatMap { [$0.title] + $0.groups.map(\.title) } + [otherTitle, favouritesTitle] }
}
