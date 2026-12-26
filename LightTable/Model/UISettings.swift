//
//  UISettings.swift
//  LightTable
//
//  SET1: the view settings kept across launches and updates, in preferences.json's one `ui` map,
//  each under the key it had in UserDefaults before (where @AppStorage kept them). `shared` is the live holder the views
//  bind to, so a change shows at once and is saved. A setting stored in another shape reads as its default and stays
//  in the file until it is next changed. The window widths in SceneStorage and the window frames are not here: they
//  are disposable view state (docs/DATA-COMPATIBILITY.md).
//

import Foundation
import LightTableKit
import Observation

@Observable
final class UISettings: @unchecked Sendable {
    static let preferencesKey = "ui"
    static let shared = UISettings(store: .shared)
    /// The Photos tab's tile size (PhotosTab).
    static let tileSizeKey = "tileSize"
    static let defaultTileSize: Double = 200
    /// PV1: the Presets box's Visual or List view (PresetsView).
    static let presetsViewModeKey = "presetsViewMode"
    /// ED1: the name of the last Preset clicked anywhere, shown under the Presets title.
    static let lastPresetKey = "lastPreset"
    /// SP1: Soft Proof's profile and options as JSON text (SoftProofSettings); the switch itself is never kept.
    static let softProofKey = "softProof"
    /// CU2: a customer page's Licences as Thumbnails or List (CustomerLicencesSection).
    static let customerLicencesViewKey = "customerLicencesView"

    /// OPEN1 (6): the Presets list's tab, folded families and scroll offset (PresetsBrowse), as JSON text.
    static let presetsBrowseKey = "presetsBrowse"
    /// OPEN1 (7): crop suggestions dismissed, by photo (earlier builds). Read once by CropSuggestionLedger, which keeps
    /// its own file since; the key is left as it is, so an earlier build still reads its own shape.
    static let cropDismissalsKey = "cropDismissals"

    /// FILMH1: the edit screen's filmstrip height in points, dragged from its top edge (LoupeBars clamps it).
    static let filmstripHeightKey = "filmstripHeight"

    enum Kind {
        case number, bool, text

        func accepts(_ value: Any) -> Bool {
            guard let number = value as? NSNumber else { return self == .text && value is String }
            let isBool = CFGetTypeID(number) == CFBooleanGetTypeID()
            switch self {
            case .bool: return isBool
            case .number: return !isBool && number.doubleValue.isFinite
            case .text: return false
            }
        }
    }

    /// Every setting kept in `ui`, with the shape it must have.
    static let kinds: [String: Kind] = [
        GridSize.key: .number, tileSizeKey: .number, GallerySort.defaultsKey: .text, PhotoshootSort.defaultsKey: .text,
        EngineChoice.key: .bool, SuperLoupePreference.key: .bool, NeuralBrushSwitch.key: .bool, EditPanelPreference.key: .bool,
        presetsViewModeKey: .text, EditCopyGroups.preferencesKey: .text, lastPresetKey: .text, EditCopyGroups.presetPreferencesKey: .text,
        softProofKey: .text, customerLicencesViewKey: .text, ModuleSwitch.describeFinalsKey: .bool,
        FocusPointsDisplay.preferencesKey: .bool, CropSuggestion.preferencesKey: .bool, PublicMode.preferencesKey: .bool, filmstripHeightKey: .number, presetsBrowseKey: .text, cropDismissalsKey: .text, DefaultPersona.key: .text, PhotoshootPins.key: .text,
        MultiFlag.key: .text, 
    ].merging(ModuleSwitch.kinds) { mine, _ in mine }

    /// The stored value when it has the setting's shape, else nil (its default).
    static func value(_ setting: String, in store: PreferencesStore) -> Any? {
        guard let value = store.ui(setting), kinds[setting]?.accepts(value) == true else { return nil }
        return value
    }

    static func bool(_ setting: String, in store: PreferencesStore) -> Bool? { value(setting, in: store) as? Bool }
    static func double(_ setting: String, in store: PreferencesStore) -> Double? { (value(setting, in: store) as? NSNumber)?.doubleValue }
    static func string(_ setting: String, in store: PreferencesStore) -> String? { value(setting, in: store) as? String }

    @ObservationIgnored private let store: PreferencesStore

    var photoGridSize: Double { didSet { if photoGridSize != oldValue { store.setUI(photoGridSize, forKey: GridSize.key) } } }
    var tileSize: Double { didSet { if tileSize != oldValue { store.setUI(tileSize, forKey: Self.tileSizeKey) } } }
    var gallerySort: GallerySort { didSet { if gallerySort != oldValue { store.setUI(gallerySort.rawValue, forKey: GallerySort.defaultsKey) } } }
    var photoshootSort: PhotoshootSort {
        didSet { if photoshootSort != oldValue { store.setUI(photoshootSort.rawValue, forKey: PhotoshootSort.defaultsKey) } }
    }
    var embeddedEngine: Bool { didSet { if embeddedEngine != oldValue { store.setUI(embeddedEngine, forKey: EngineChoice.key) } } }
    var superLoupe: Bool { didSet { if superLoupe != oldValue { store.setUI(superLoupe, forKey: SuperLoupePreference.key) } } }
    var neuralBrush: Bool { didSet { if neuralBrush != oldValue { store.setUI(neuralBrush, forKey: NeuralBrushSwitch.key) } } }
    /// An unknown string (a newer LightTable's mode) reads as Visual and stays in the file until the mode is changed.
    var presetsViewMode: PresetsViewMode {
        didSet { if presetsViewMode != oldValue { store.setUI(presetsViewMode.rawValue, forKey: Self.presetsViewModeKey) } }
    }

    /// CU2: an unknown string reads as Thumbnails and stays in the file until the view is changed.
    var customerLicencesView: CustomerLicencesViewMode {
        didSet { if customerLicencesView != oldValue { store.setUI(customerLicencesView.rawValue, forKey: Self.customerLicencesViewKey) } }
    }

    /// Text that is not a JSON object reads as the defaults and stays in the file until the settings are changed.
    var softProof: SoftProofSettings {
        didSet { if softProof != oldValue { store.setUI(softProof.text, forKey: Self.softProofKey) } }
    }

    /// FP1: the loupe's Focus Points switch, off until turned on.
    var focusPoints: Bool { didSet { if focusPoints != oldValue { store.setUI(focusPoints, forKey: FocusPointsDisplay.preferencesKey) } } }

    /// CROP-HINTS-OFF: the crop tool's Suggested crop and Level pills, off until turned on (CropSuggestion).
    var cropSuggestions: Bool {
        didSet { if cropSuggestions != oldValue { store.setUI(cropSuggestions, forKey: CropSuggestion.preferencesKey) } }
    }

    /// PUBLIC-BLUR: View › Public Mode, off until turned on; kept across launches.
    var publicMode: Bool { didSet { if publicMode != oldValue { store.setUI(publicMode, forKey: PublicMode.preferencesKey) } } }

    var filmstripHeight: Double {
        didSet { if filmstripHeight != oldValue { store.setUI(filmstripHeight, forKey: Self.filmstripHeightKey) } }
    }

    /// OPEN1 (6): text that is not this shape reads as the defaults and stays in the file until the list is next changed.
    var presetsBrowse: PresetsBrowse {
        didSet { if presetsBrowse != oldValue { store.setUI(presetsBrowse.text, forKey: Self.presetsBrowseKey) } }
    }

    var lastPreset: String? { didSet { if lastPreset != oldValue { store.setUI(lastPreset, forKey: Self.lastPresetKey) } } }
    /// FBB1: the persona LightTable opens with (DefaultPersona); nil never chosen, "" chosen to be none.
    var defaultPersona: String? { didSet { if defaultPersona != oldValue { store.setUI(defaultPersona, forKey: DefaultPersona.key) } } }
    /// PIN1: the photoshoots pinned to the top of Home, by record id (PhotoshootPins).
    var pinnedPhotoshoots: [String] {
        didSet { if pinnedPhotoshoots != oldValue { store.setUI(PhotoshootPins.text(pinnedPhotoshoots), forKey: PhotoshootPins.key) } }
    }
    /// MULTI-FLAG: the photoshoots (record ids) where P, U and X mark every checked photo without asking first.
    var multiFlagNoAsk: [String] {
        didSet { if multiFlagNoAsk != oldValue { store.setUI(PhotoshootPins.text(multiFlagNoAsk), forKey: MultiFlag.key) } }
    }
    /// ED1: Settings › Modules, each switch by its key (ModuleSwitch); one never set reads as its default.
    var modules: [String: Bool] {
        didSet { for (key, on) in modules where on != oldValue[key] { store.setUI(on, forKey: key) } }
    }

    func isOn(_ module: ModuleSwitch) -> Bool { modules[module.key] ?? module.defaultOn }
    func set(_ module: ModuleSwitch, on: Bool) { modules[module.key] = on }

    /// The defaults are the ones the @AppStorage bindings had.
    init(store: PreferencesStore) {
        self.store = store
        photoGridSize = Self.double(GridSize.key, in: store) ?? GridSize.standard
        tileSize = Self.double(Self.tileSizeKey, in: store) ?? Self.defaultTileSize
        gallerySort = Self.string(GallerySort.defaultsKey, in: store).flatMap(GallerySort.init(rawValue:)) ?? .initial
        photoshootSort = Self.string(PhotoshootSort.defaultsKey, in: store).flatMap(PhotoshootSort.init(rawValue:)) ?? .initial
        embeddedEngine = EngineChoice.embedded(in: store)
        superLoupe = Self.bool(SuperLoupePreference.key, in: store) ?? true
        neuralBrush = NeuralBrushSwitch.on(in: store)
        presetsViewMode = Self.string(Self.presetsViewModeKey, in: store).flatMap(PresetsViewMode.init(rawValue:)) ?? .visual
        customerLicencesView = Self.string(Self.customerLicencesViewKey, in: store).flatMap(CustomerLicencesViewMode.init(rawValue:)) ?? .visual
        lastPreset = Self.string(Self.lastPresetKey, in: store)
        presetsBrowse = Self.string(Self.presetsBrowseKey, in: store).flatMap(PresetsBrowse.init(text:)) ?? PresetsBrowse()
        defaultPersona = Self.string(DefaultPersona.key, in: store)
        pinnedPhotoshoots = PhotoshootPins.ids(text: Self.string(PhotoshootPins.key, in: store))
        multiFlagNoAsk = PhotoshootPins.ids(text: Self.string(MultiFlag.key, in: store))
        focusPoints = Self.bool(FocusPointsDisplay.preferencesKey, in: store) ?? false
        cropSuggestions = Self.bool(CropSuggestion.preferencesKey, in: store) ?? false
        publicMode = Self.bool(PublicMode.preferencesKey, in: store) ?? false
        filmstripHeight = LoupeBars.clampedFilmstripHeight(Self.double(Self.filmstripHeightKey, in: store) ?? Double(LoupeBars.filmstripHeight))
        softProof = Self.string(Self.softProofKey, in: store).flatMap(SoftProofSettings.init(text:)) ?? SoftProofSettings()
        modules = Dictionary(uniqueKeysWithValues: ModuleSwitch.allCases.compactMap { module in
            Self.bool(module.key, in: store).map { (module.key, $0) }
        })
        // CAP1: AN1's Describe Finals switch, when set, is Analyse Finals' first value, written under the new key once.
        if modules[ModuleSwitch.analyseFinals.key] == nil, let old = Self.bool(ModuleSwitch.describeFinalsKey, in: store) {
            modules[ModuleSwitch.analyseFinals.key] = old
            store.setUI(old, forKey: ModuleSwitch.analyseFinals.key)
        }
    }
}

/// OPEN1: where the Presets list was left, so a step to another photo (and a relaunch) keeps it:
/// the family tab, the folded family headings and how far down each tab was scrolled.
struct PresetsBrowse: Codable, Equatable {
    var category: String?
    var collapsed: [String] = []
    /// Per family tab (`tabKey`), how far down it was scrolled.
    var offsets: [String: Double] = [:]

    /// The All tab is "".
    static func tabKey(_ category: String?) -> String { category ?? "" }

    init(category: String? = nil, collapsed: [String] = [], offsets: [String: Double] = [:]) {
        (self.category, self.collapsed, self.offsets) = (category, collapsed, offsets)
    }

    var text: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// Nil when the text is not a JSON object of this shape.
    init?(text: String) {
        guard let decoded = try? JSONDecoder().decode(PresetsBrowse.self, from: Data(text.utf8)) else { return nil }
        self = decoded
    }
}

/// FBB1: the persona LightTable opens with, so Photoshoots, Galleries, Customers and Collages are
/// clickable at once. Kept as `defaultPersona` in preferences.json's `ui` map: a persona id, or "" for none.
enum DefaultPersona {
    static let key = "defaultPersona"
    /// Never chosen yet: Intrepid Libertine when that persona exists (his choice), written once so a later "None" sticks.
    static let seed = "intrepid-libertine"
    static let noneLabel = "None (open on Personas)"
    static let help = "The persona LightTable opens with, so Photoshoots, Galleries, Customers and Collages work at once"

    /// The persona to open with, and the value to write the first time (nil: nothing to write).
    static func resolve(stored: String?, personas: [Persona]) -> (open: String?, write: String?) {
        let usable = personas.filter { !$0.isExample }
        guard let stored else {
            return usable.contains { $0.id == seed } ? (seed, seed) : (nil, nil)
        }
        return (usable.contains { $0.id == stored } ? stored : nil, nil)
    }
}

/// ED1: Settings › Modules, the parts of LightTable that can be hidden without touching their data. Add a case (with its
/// key, words and default) to add a switch; the section lists every case.
enum ModuleSwitch: String, CaseIterable, Identifiable {
    case webshop
    /// AN1, CAP1: Finals analysis, the background run that writes a description and keywords for each final into its
    /// photoshoot's analysis.json. Off by default; off stops it, and nothing is removed.
    case analyseFinals
    /// V3: culling hints on Originals (soft, eyes maybe closed, similar): chips and badges in the cull view, and the
    /// Vision read behind them. On by default; off hides them and stops the read, and nothing is removed.
    case cullingHints
    /// SCAN1, 208-E5: a new 3, 4 or 5 star rating on an original also marks it Selected for editing. On by default; off stops it.
    case selectRatedForEditing
    /// ASK-UX-f: PhotoBomb's buttons, menu items and status chips, its status reading and Artemis's send_to_photobomb.
    /// On by default; off hides them and stops the reading, and no PhotoBomb data or mark is changed.
    case photoBomb

    var id: String { rawValue }
    /// Its key in preferences.json's `ui` map.
    var key: String {
        switch self {
        case .webshop: "showWebshop"
        case .analyseFinals: "analyseFinals"
        case .cullingHints: "cullingHints"
        case .selectRatedForEditing: "selectRatedForEditing"
        case .photoBomb: "photoBomb"
        }
    }

    /// CAP1: AN1's key for Analyse Finals (then Describe Finals), read when the new one is not set yet.
    static let describeFinalsKey = "describeFinals"

    /// Webshop: on until it is turned off, so nothing changes for anyone who never touches it. Analyse Finals: off until
    /// it is turned on (CAP1, the user). Culling Hints: on (V3, the user).
    var defaultOn: Bool { self != .analyseFinals }

    // PLACEHOLDER WORDING: The user to change.
    static let heading = "Modules"
    static let tab = "Modules"

    var label: String {
        switch self {
        case .webshop: "Show Webshop Elements"
        case .analyseFinals: "Analyse Finals"
        case .cullingHints: "Culling Hints"
        case .selectRatedForEditing: "Select 3 to 5 Star Photos for Editing"
        case .photoBomb: "PhotoBomb"
        }
    }

    var help: String {
        switch self {
        case .webshop: "Off hides the webshop panels on Finals and the Licensed photos filter. Nothing saved is changed."
        case .analyseFinals: "While the Mac is idle, Apple's on-device model analyses each final: a short description and keywords, kept in the photoshoot's analysis.json under the RAW it was made from, so ⌘F can find photos by what is in them. Nothing is written beside your photos. Your own words are never written over. Off stops it; nothing is removed."
        case .cullingHints: "After an import, while the Mac is idle, Apple Vision looks at each original for frames that may be soft, eyes that may be closed and near-duplicates, shown as filters and small badges in the Originals grid only. Hints only: nothing is picked, rejected, rated or flagged. The facts are kept in the photoshoot's analysis.json; similarity data stays on this Mac. Off hides them and stops the analysis; nothing is removed."
        case .selectRatedForEditing: "Rating an original 3, 4 or 5 stars also marks it Selected for editing. Only new ratings do this: photos already rated are not touched, and lowering a rating never takes the selection off. Off stops it; nothing is removed."
        case .photoBomb: "Off hides Send to PhotoBomb and PhotoBomb's status chips in galleries, and stops reading PhotoBomb's status. Nothing saved is changed; on again brings it all back."
        }
    }

    static var kinds: [String: UISettings.Kind] { Dictionary(uniqueKeysWithValues: allCases.map { ($0.key, UISettings.Kind.bool) }) }
}
