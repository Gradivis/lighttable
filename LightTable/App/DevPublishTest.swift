//
//  DevPublishTest.swift
//  LightTable
//
//  `LightTable --publish-dev-test [--credentials-out <file>]` (Debug builds) publishes a throwaway gallery to the DEV
//  engine through the real pipeline (PublishJob and RsyncTarget), then quits. It runs before the app's window or
//  library exist, so it never reads the user's galleries, personas, credentials or Keychain: PINs and links are in
//  memory, and the gallery is six generated images (not photographs) carrying a made-up GPS position, in a temporary
//  Finals folder that is removed afterwards. Code LIGHTTABLETEST, slug lighttable-test, a placeholder originals link
//  (`originalsURL`), two profiles (Anna web size only; Ben allowed the originals link), a Master PIN. Nothing goes to
//  full/, and any full-size files an older run left there are deleted. The throwaway PINs and links, and what each
//  visitor should and should not see, go only to the `--credentials-out` file (mode 600), never to the output.
//
//  `LightTable --publish-dev-test --remove` removes that one folder from DEV again, and nothing else.
//
//  The server comes from the environment and there is no default: LT_DEV_TEST_HOST (an SSH alias or host),
//  LT_DEV_TEST_USER, LT_DEV_TEST_BASE (the DEV engine's folder, as `~/dev.example.com/proofs`) and LT_DEV_TEST_ADDRESS
//  (`dev.example.com`). The code is always LIGHTTABLETEST. The SSH login is made once (ControlMaster) and never
//  retried. The port comes from `ssh -G`, which reads ~/.ssh/config without connecting.
//

#if DEBUG
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor
enum DevPublishTest {
    static let flag = "--publish-dev-test"
    static let isRunning = CommandLine.arguments.contains(flag)
    private nonisolated static func setting(_ key: String) -> String { ProcessInfo.processInfo.environment["LT_DEV_TEST_" + key] ?? "" }
    static let host = setting("HOST")
    static let user = setting("USER")
    nonisolated static let base = setting("BASE")
    static let address = setting("ADDRESS")
    static let code = "LIGHTTABLETEST"
    static let slug = "lighttable-test"
    static let originalsURL = "https://drive.proton.me/urls/lighttable-test-placeholder"

    /// Runs and exits when asked; called before anything else in the app is made, so no window ever opens.
    static func runIfAsked() {
        guard isRunning else { return }
        Task { exit(await run(CommandLine.arguments)) }
        while true { _ = RunLoop.main.run(mode: .default, before: .distantFuture) }
    }

    static func run(_ arguments: [String]) async -> Int32 {
        guard ![host, user, base, address].contains("") else {
            print("Set LT_DEV_TEST_HOST, LT_DEV_TEST_USER, LT_DEV_TEST_BASE and LT_DEV_TEST_ADDRESS; nothing was sent.")
            return 1
        }
        let ssh = await ConnectionTest.process(ConnectionTest.ssh, ["-G", host], timeout: 10)
        guard ssh.status == 0, let port = port(fromSSHConfig: ssh.stdout, user: user) else {
            print("ssh -G \(host) did not give user \(user) and a port; nothing was sent.\n\(ssh.stderr)")
            return 1
        }
        let target = RsyncTarget(server: WebServer(host: host, user: user, port: port), environment: .dev, base: base, address: address)
        if let problem = target.problem(code: code) { print(problem); return 1 }
        let out = arguments.firstIndex(of: "--credentials-out").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        let status = arguments.contains("--remove") ? await remove(target) : await publish(target, credentialsOut: out)
        _ = await target.runner(ConnectionTest.ssh, target.sshOptions + ["-O", "exit", "--", target.destination])
        return status
    }

    /// The port `ssh -G` resolves for the alias, provided it also resolves to the expected user.
    nonisolated static func port(fromSSHConfig text: String, user: String) -> Int? {
        var values: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            // Keys compared without case: some ssh versions print "User" where the rest are lowercase.
            if parts.count == 2, values[parts[0].lowercased()] == nil { values[parts[0].lowercased()] = parts[1] }
        }
        guard values["user"] == user, let port = values["port"].flatMap(Int.init), (1...65535).contains(port) else { return nil }
        return port
    }

    /// The remote command removing exactly `<base>/<code>`, or nil for anything but a plain folder in the home folder and this harness's own code.
    /// Nil too for any base but the configured one, so no other site's folder can be named.
    /// It refuses unless the base is an engine (bin/version.php) and the gallery folder is there.
    nonisolated static func removalCommand(base: String, code: String, configured: String = DevPublishTest.base) -> String? {
        guard base == configured, base.range(of: #"\A~(/[A-Za-z0-9_-][A-Za-z0-9._-]*)+\z"#, options: .regularExpression) != nil, code == "LIGHTTABLETEST" else { return nil }
        let folder = "\(base)/\(code)"
        return "cd && test -f \(base)/bin/version.php && test -d \(folder) && rm -r -- \(folder) && echo REMOVED"
    }

    private static func remove(_ target: RsyncTarget) async -> Int32 {
        guard let command = removalCommand(base: target.base, code: code) else { print("Refused: not the test gallery."); return 1 }
        let output = await target.runner(ConnectionTest.ssh, target.sshOptions + ["--", target.destination, command])
        guard output.status == 0, output.stdout.contains("REMOVED") else {
            print("Not removed (ssh status \(output.status)); not retried.\n\(output.stderr)")
            return 1
        }
        print("Removed \(code) from DEV.")
        return 0
    }

    private static func publish(_ target: RsyncTarget, credentialsOut: String?) async -> Int32 {
        let scratch = FileManager.default.runTemporaryDirectory.appending(path: "LightTableDevPublishTest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let finals = scratch.appending(path: "Finals")
        do {
            for (index, path) in ["Neon/neon-1.jpg", "Neon/neon-2.jpg", "Neon/neon-3.jpg",
                                  "Garden/garden-1.jpg", "Garden/garden-2.jpg", "Garden/garden-3.jpg"].enumerated() {
                let url = finals.appending(path: path)
                try makeImage(url, index: index)
                guard hasGPS(url) else { print("The generated \(path) has no GPS to prove stripping with."); return 1 }
            }
        } catch { print("Could not make the test images: \(error.localizedDescription)"); return 1 }

        let gallery = Gallery(folder: finals)
        gallery.name = "LightTable DEV test"
        gallery.proofCode = code
        gallery.slug = slug
        gallery.downloads = .web
        gallery.masterDownloads = .off
        gallery.originalsURL = originalsURL
        gallery.master = MasterAccess(enabled: true, open: false, pin: gallery.freshPIN())
        gallery.profiles = [Profile(id: "anna", name: "Anna", pin: gallery.freshPIN(), linkToken: Gallery.freshToken())]
        gallery.profiles.append(Profile(id: "ben", name: "Ben", pin: gallery.freshPIN(), linkToken: Gallery.freshToken(), downloads: .full))
        gallery.save()

        let job = PublishJob(environment: .dev)
        print("Publishing \(gallery.photos.count) generated images to DEV as \(code)...")
        // Each phase as it starts, so the output shows the server check ran and passed before the engine and upload.
        let watcher = Task {
            var last = ""
            while !Task.isCancelled {
                let now = phaseName(job.phase)
                if now != last { print("  phase: \(now)"); last = now }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        await job.run(gallery: gallery, target: target, staging: scratch.appending(path: "staging"))
        watcher.cancel()
        print("  phase: \(phaseName(job.phase)) (final)")
        guard case let .done(link) = job.phase else {
            if case let .failed(message) = job.phase { print("Publish failed: \(message)") }
            return 1
        }
        print("Published: \(link?.absoluteString ?? "(no address)")")
        if let credentialsOut {
            do { try writeCredentials(gallery, to: URL(fileURLWithPath: (credentialsOut as NSString).expandingTildeInPath)) }
            catch { print("Could not write the credentials file: \(error.localizedDescription)"); return 1 }
            print("Throwaway PINs and links written to \(credentialsOut) (mode 600).")
        }

        // Through the login already made, never a new one: `-O check` first, and the listing only if it answers.
        let check = await target.runner(ConnectionTest.ssh, target.sshOptions + ["-O", "check", "--", target.destination])
        guard check.status == 0 else { print("The SSH session had closed, so the folder was not listed."); return 0 }
        let listing = await target.runner(ConnectionTest.ssh, target.sshOptions + ["--", target.destination,
                                                                                    "cd && find \(base)/\(code) -maxdepth 2 -printf '%M %P\\n' | sort -k2" + originalsReport])
        print("Remote \(code)/ (mode, path), then the originals link as config.json and manifest.json have it:\n" + listing.stdout)
        return 0
    }

    /// Run on the server after the listing: the originals link and each profile's downloads from config.json (never a
    /// hash or PIN), and how many photos manifest.json still gives a `full` file (0 since alpha 12).
    // PHP does not expand `~`, so the folder is given relative to the home the command has already cd'd to.
    private static let folder = "\(base.dropFirst(2))/\(code)"
    private static let originalsReport = """
         && php -r '$c = json_decode(file_get_contents("\(folder)/config.json"), true); \
        echo "originals_url=", $c["downloads"]["originals_url"] ?? "(none)", "\\n"; \
        echo "gallery downloads=", json_encode(array_diff_key($c["downloads"] ?? [], ["originals_url" => 1])), "\\n"; \
        foreach ($c["profiles"] ?? [] as $k => $p) { echo "profile ", $p["id"] ?? $k, " downloads=", json_encode($p["downloads"] ?? null), "\\n"; } \
        $m = json_decode(file_get_contents("\(folder)/manifest.json"), true); \
        $n = 0; foreach ($m["sets"] ?? [] as $s) { foreach ($s["images"] ?? [] as $i) { if (isset($i["full"])) $n++; } } \
        echo "manifest images with full=", $n, "\\n";'
        """

    private static func phaseName(_ phase: PublishJob.Phase) -> String {
        switch phase {
        case let .uploading(step): "uploading (\(step))"
        case let .done(link): "done (\(link?.absoluteString ?? "no address"))"
        case let .failed(message): "failed: \(message)"
        case let .stopped(message): "stopped: \(message)"
        default: "\(phase)"
        }
    }

    /// A generated image, never a photograph: bands of colour, with a made-up GPS position, camera and date.
    nonisolated static func makeImage(_ url: URL, index: Int) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let (width, height) = index % 2 == 0 ? (2400, 1600) : (1600, 2400)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw WebVariants.Failure(message: "no bitmap context")
        }
        let hue = CGFloat(index) / 6
        for band in 0..<12 {
            let shade = CGFloat(band) / 12
            context.setFillColor(CGColor(red: 0.2 + 0.6 * hue, green: 0.3 + 0.5 * shade, blue: 0.9 - 0.6 * hue, alpha: 1))
            context.fill(CGRect(x: 0, y: band * height / 12, width: width, height: height / 12 + 1))
        }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.85))
        for dot in 0...index { context.fillEllipse(in: CGRect(x: 120 + dot * 260, y: 120, width: 200, height: 200)) }
        guard let image = context.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw WebVariants.Failure(message: "could not write \(url.lastPathComponent)")
        }
        let props: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 10.5, kCGImagePropertyGPSLatitudeRef: "N",
                                            kCGImagePropertyGPSLongitude: 30.5, kCGImagePropertyGPSLongitudeRef: "W"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "LightTable", kCGImagePropertyTIFFModel: "Generated test image"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:11:07 12:00:00"],
        ]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw WebVariants.Failure(message: "could not write \(url.lastPathComponent)") }
    }

    nonisolated static func hasGPS(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return false }
        return props[kCGImagePropertyGPSDictionary] != nil
    }

    /// The gallery's address, Master PIN and each profile's PIN and link, then what each visitor should see, for a
    /// person checking the gallery by hand.
    static func credentialsText(_ gallery: Gallery, address: String) -> String {
        let page = "https://\(address)/proofs/\(gallery.slug)/"
        var lines = ["# Throwaway values for the LightTable DEV test gallery \(gallery.proofCode). Not real credentials.",
                     "url=\(page)", "originals_url=\(gallery.originalsURL)", "master_pin=\(gallery.master.pin)"]
        for p in gallery.profiles {
            lines += ["\(p.id)_downloads=\((p.downloads ?? gallery.downloads).rawValue)", "\(p.id)_pin=\(p.pin)",
                      "\(p.id)_token=\(p.linkToken)", "\(p.id)_link=\(page)?k=\(p.linkToken)"]
        }
        lines.append("# Visitor checks:")
        for p in gallery.profiles {
            let level = p.downloads ?? gallery.downloads
            let web = level.web ? "web-size downloads work" : "no downloads"
            let link = level.full ? "the originals link is shown and opens \(gallery.originalsURL)" : "no originals link anywhere on the page"
            lines.append("# - \(p.name): \(web); \(link).")
        }
        lines.append("# - Master PIN: \(gallery.masterDownloads.web ? "web-size downloads work" : "browse only, no downloads"); "
                     + (gallery.masterDownloads.full ? "the originals link is shown." : "no originals link."))
        lines.append("# - Everyone: no download.php?size=full link on the page; full/ on the server is empty.")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Made with mode 600 from the start, never written first and narrowed after. Replaces only an ordinary file: a
    /// folder, a symbolic link (even a dangling one, never followed) or anything else at the path is refused untouched.
    static func writeCredentials(_ gallery: Gallery, to url: URL) throws {
        let fm = FileManager.default
        if url.path.hasSuffix("/") { throw WebVariants.Failure(message: "\(url.path) is a folder, not a file; nothing written.") }
        var info = stat()
        if lstat(url.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG else {
                throw WebVariants.Failure(message: "\(url.path) is not an ordinary file (a folder or a link?); left as it is, nothing written.")
            }
            try fm.removeItem(at: url)
        } else if errno != ENOENT {
            throw WebVariants.Failure(message: "\(url.path) could not be checked; nothing written.")
        }
        guard fm.createFile(atPath: url.path, contents: Data(credentialsText(gallery, address: address).utf8),
                            attributes: [.posixPermissions: 0o600]) else {
            throw WebVariants.Failure(message: "could not create \(url.path)")
        }
    }
}
#endif
