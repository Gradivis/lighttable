//
//  SuperDenoise.swift
//  LightTable
//
//  Slice RF1, Super Denoise (RawForge, github rymuelle/RawForge, MIT): the pure parts. RawForge's command-line tool
//  denoises a RAW once into a DNG, then the bundled `finish_dng.py` puts the original's levels, orientation, crop,
//  colour matrix and EXIF back on it; the result is cached beside the RAW as `<name>.superdenoise.dng`. Everything
//  here only builds argument lists, paths and progress; SuperDenoiseRunner runs them.
//  ND-XT: Fujifilm X-Trans RAFs go to RawForge's X-Trans model.
//  ND-TONE: the result takes its colour from the engine's DNG of the RAW, so it develops with the RAW's tone and white
//  balance.
//

import Foundation

/// The colour filter over the sensor. RawForge's Bayer models refuse X-Trans ("Unsupported Bayer pattern").
enum SuperDenoiseSensor: Equatable, Sendable {
    case bayer
    /// Fujifilm's 6x6 X-Trans. RawForge's X-Trans models demosaic with LibRaw (AHD) before the model.
    case xTrans

    /// Only Fujifilm makes X-Trans sensors, and not every Fujifilm camera has one (GFX and X-A are Bayer), so a RAF or a
    /// DNG is asked (`finish_dng.py --cfa`); every other RAW is Bayer.
    static func needsProbe(_ raw: URL) -> Bool { ["raf", "dng"].contains(raw.pathExtension.lowercased()) }

    /// The probe's last stdout line, `{"cfa": [rows, cols]}`; nil for anything else.
    init?(probeOutput: String) {
        guard let line = probeOutput.split(whereSeparator: \.isNewline).last,
              let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let repeatSize = object["cfa"] as? [Int] else { return nil }
        switch repeatSize {
        case [2, 2]: self = .bayer
        case [6, 6]: self = .xTrans
        default: return nil
        }
    }
}

/// Which RawForge model; never TreeNetDenoiseHeavy (the decision: too slow for what it adds).
enum SuperDenoiseQuality: String, CaseIterable, Sendable {
    /// About 19 s for 22 MP on the test Mac, the default.
    case light
    /// "High quality", about 61 s for 22 MP.
    case high

    /// X-Trans has one TreeNet model, the family both Bayer tiers use; it is about 35 s for the 24 MP X-T2 RAF, so it
    /// serves both. RestormerXTrans took 54 s for a 1.5 MP crop (about 12 minutes a frame) and XFormerXTrans2 fails in
    /// RawForge 0.3.4 (it is fed float16, the model wants float32).
    func model(for sensor: SuperDenoiseSensor) -> String {
        switch (sensor, self) {
        case (.xTrans, _): return "TreeNetDenoiseXTrans"
        case (.bayer, .light): return "TreeNetDenoiseLight"
        case (.bayer, .high): return "TreeNetDenoise"
        }
    }
}

/// RawForge's progress: tqdm without a total, `\r`-separated `300it [00:11,  5.04it/s]` lines on stderr, one count per
/// batch of tiles. The expected total is worked out from the picture's size the way RawForge tiles it.
enum SuperDenoiseTiles {
    static let tileSize = 256
    static let overlap = 0.25
    /// RawForge's batch size: two tiles per count for the Bayer TreeNet models, one for X-Trans (its registry entry).
    static func batchSize(for sensor: SuperDenoiseSensor) -> Int { sensor == .xTrans ? 1 : 2 }

    /// Tiles along one side, as blended_tiling_numpy places them: every `tileSize * (1 - overlap)` pixels, the last
    /// one pushed back to end at the edge.
    static func tiles(along length: Int) -> Int {
        guard length > tileSize else { return 1 }
        let stride = Int(Double(tileSize) * (1 - overlap))
        return 1 + (length - tileSize + stride - 1) / stride
    }

    /// The count tqdm reaches for a picture of this size (the visible sensor area); nil when the size is unknown.
    static func expectedCount(width: Int, height: Int, sensor: SuperDenoiseSensor = .bayer) -> Int? {
        guard width > 0, height > 0 else { return nil }
        let tiles = self.tiles(along: width) * self.tiles(along: height)
        let batch = batchSize(for: sensor)
        return (tiles + batch - 1) / batch
    }

    /// The last `<n>it` count in what stderr has said so far; other lines (onnxruntime's warnings) are skipped.
    static func lastCount(in text: String) -> Int? {
        for line in text.split(whereSeparator: { $0 == "\r" || $0 == "\n" }).reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let range = trimmed.range(of: #"^\d+(?=it\b)"#, options: .regularExpression) else { continue }
            return Int(trimmed[range])
        }
        return nil
    }

    /// 0...1, or nil (an indeterminate bar) when either the count or the expected total is unknown.
    static func fraction(count: Int?, expected: Int?) -> Double? {
        guard let count, let expected, expected > 0 else { return nil }
        return min(1, max(0, Double(count) / Double(expected)))
    }
}

/// One program and its arguments, always run as an argument array, never through a shell.
struct SuperDenoiseCommand: Equatable, Sendable {
    let executable: URL
    let arguments: [String]

    static func rawForge(venv: URL) -> URL { venv.appending(path: "bin/rawforgeonnx") }
    static func python(venv: URL) -> URL { venv.appending(path: "bin/python3") }

    static func denoise(venv: URL, raw: URL, output: URL, quality: SuperDenoiseQuality,
                        sensor: SuperDenoiseSensor = .bayer) -> SuperDenoiseCommand {
        SuperDenoiseCommand(executable: rawForge(venv: venv),
                            arguments: [quality.model(for: sensor), raw.path, output.path, "--cfa", "--device", "cpu",
                                        "--tile_size", String(SuperDenoiseTiles.tileSize)])
    }

    /// Reads the RAW's CFA repeat (a fraction of a second); see SuperDenoiseSensor.
    static func probe(venv: URL, script: URL, raw: URL) -> SuperDenoiseCommand {
        SuperDenoiseCommand(executable: python(venv: venv), arguments: ["-I", script.path, "--cfa", raw.path])
    }

    /// `-I`: the venv's own packages only, never the user's site folder or PYTHONPATH. ND-TONE: `colour` is the engine's
    /// DNG of the RAW (`lt.cameraColourDng`), whose colour tags the result takes, so it develops with the RAW's tone and
    /// white balance.
    static func finish(venv: URL, script: URL, raw: URL, denoised: URL, output: URL, colour: URL? = nil) -> SuperDenoiseCommand {
        SuperDenoiseCommand(executable: python(venv: venv),
                            arguments: ["-I", script.path, raw.path, denoised.path, output.path] + [colour?.path].compactMap { $0 })
    }

    /// The child's environment: Homebrew's bin on PATH (exiftool, for the EXIF copy), no inherited Python settings.
    static func environment(from parent: [String: String]) -> [String: String] {
        var child = parent.filter { !$0.key.hasPrefix("PYTHON") }
        let path = parent["PATH"].map { $0.split(separator: ":").map(String.init) } ?? ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        child["PATH"] = (path.contains(SuperDenoiseSetup.homebrewBin) ? path : path + [SuperDenoiseSetup.homebrewBin]).joined(separator: ":")
        return child
    }
}

/// Where Super Denoise keeps things. The venv lives in LightTable's own engine folder (beside the old denoise models);
/// RawForge keeps its downloaded weights in its own default cache.
enum SuperDenoisePaths {
    static let suffix = ".superdenoise.dng"
    /// ND-TONE: `finish_dng.py` writes this as the result's TIFF ImageDescription. A result without it was made before
    /// the RAW's colour was carried over (it develops darker and off-white), so it is made again. 3: one marked 2 can have
    /// its clipped highlights whitened (a sky's blue lost), as they were not found clipped.
    static let finishMark = "LightTable Neural Denoise 3"

    /// The cached result, beside the RAW: `IMG_0001.CR2` gives `IMG_0001.superdenoise.dng`.
    static func derived(for raw: URL) -> URL {
        raw.deletingLastPathComponent().appending(path: raw.deletingPathExtension().lastPathComponent + suffix)
    }

    /// A hidden, unique working file beside the RAW for one stage of one run.
    static func temporary(for raw: URL, stage: String, id: UUID = UUID()) -> URL {
        raw.deletingLastPathComponent()
            .appending(path: ".\(raw.deletingPathExtension().lastPathComponent).superdenoise-\(id.uuidString).\(stage).dng")
    }

    static func rawForgeFolder(in configFolder: URL) -> URL {
        configFolder.appending(path: "RawForge", directoryHint: .isDirectory)
    }

    static func venv(in configFolder: URL) -> URL {
        rawForgeFolder(in: configFolder).appending(path: "venv", directoryHint: .isDirectory)
    }

    /// The bundled finishing script (Resources/RawForge, copied in as a folder).
    static var bundledScript: URL? {
        Bundle.main.url(forResource: "RawForge", withExtension: nil)?.appending(path: "finish_dng.py")
    }
}

/// How the venv is made: Python 3.12 or 3.11 (RawForge needs 3.11 or newer; 3.13 is untried), `python -m venv`,
/// then pip with the pinned RawForge and rawpy (rawpy also comes with RawForge, through RawHandler).
enum SuperDenoiseSetup {
    static let homebrewBin = "/opt/homebrew/bin"
    static let pythonNames = ["python3.12", "python3.11"]
    static let rawForgeVersion = "0.3.4"
    static let packages = ["rawforgeonnx[cpu]==\(rawForgeVersion)", "rawpy"]

    enum Step: String, CaseIterable, Sendable {
        case createVenv, installPackages, checkVersion
    }

    /// The first Python 3.12, then 3.11, on PATH or in Homebrew's bin.
    static func findPython(path: String?, isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)) -> URL? {
        var folders = (path ?? "").split(separator: ":").map(String.init).filter { !$0.isEmpty }
        if !folders.contains(homebrewBin) { folders.append(homebrewBin) }
        for name in pythonNames {
            for folder in folders {
                let candidate = (folder as NSString).appendingPathComponent(name)
                if isExecutable(candidate) { return URL(fileURLWithPath: candidate) }
            }
        }
        return nil
    }

    static func command(_ step: Step, python: URL, venv: URL) -> SuperDenoiseCommand {
        let pip = venv.appending(path: "bin/pip")
        switch step {
        case .createVenv: return SuperDenoiseCommand(executable: python, arguments: ["-m", "venv", venv.path])
        case .installPackages: return SuperDenoiseCommand(executable: pip, arguments: ["install", "--disable-pip-version-check"] + packages)
        case .checkVersion: return SuperDenoiseCommand(executable: pip, arguments: ["show", "rawforgeonnx"])
        }
    }

    /// The `Version:` line of `pip show`.
    static func version(fromPipShow output: String) -> String? {
        for line in output.split(whereSeparator: \.isNewline) where line.hasPrefix("Version:") {
            return line.dropFirst("Version:".count).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    static func isSetUp(venv: URL, fileManager: FileManager = .default) -> Bool {
        fileManager.isExecutableFile(atPath: SuperDenoiseCommand.rawForge(venv: venv).path)
            && fileManager.isExecutableFile(atPath: SuperDenoiseCommand.python(venv: venv).path)
    }
}
