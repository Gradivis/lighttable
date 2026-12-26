//
//  Invitation.swift
//  LightTable
//
//  The invitation hook (docs/CONTRACT.md section 9): `php <base>/bin/invite.php <CODE> <profile>` over SSH, with the
//  plaintext PIN and link token only on stdin. LightTable builds the request and says who it would go to, but sends
//  nothing: email is for later, so the command always carries `--dry-run` and nothing in the app runs it yet.
//

import Foundation

struct Invitation: Equatable {
    /// Nothing in LightTable sends an invitation yet; the request is always a dry run.
    static let sendsEmail = false

    let profile: String
    /// The remote command, with no secret in it.
    let command: String
    /// What goes on stdin: `pin` and `link_token` (either or both), and `base_url`, which invite.php needs when
    /// install.php leaves it unset (as intrepidlibertine.com's does).
    let input: Data

    /// The request for one profile, or nil when it has no valid email, neither PIN nor link, or a folder, code or id
    /// that can't be passed to a remote shell. `galleryBase` is `https://<host><path>`, as the gallery's links use.
    static func request(base: String, code: String, profile: Profile, galleryBase: String) -> Invitation? {
        guard RsyncTarget.plainFolder(base), code.range(of: "^[A-Z0-9]{1,40}$", options: .regularExpression) != nil,
              profile.id.range(of: "^[a-z0-9-]{1,40}$", options: .regularExpression) != nil,
              isEmail(profile.email), !(profile.pin.isEmpty && profile.linkToken.isEmpty) else { return nil }
        var payload: [String: String] = ["base_url": String(galleryBase.reversed().drop { $0 == "/" }.reversed())]
        if !profile.pin.isEmpty { payload["pin"] = profile.pin }
        if !profile.linkToken.isEmpty { payload["link_token"] = profile.linkToken }
        guard let input = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return Invitation(profile: profile.id, command: "cd && php -d log_errors=0 \(base)/bin/invite.php \(code) \(profile.id) --dry-run",
                          input: input)
    }

    /// Roughly what PHP's FILTER_VALIDATE_EMAIL takes: one @, no spaces, a dotted domain.
    static func isEmail(_ text: String) -> Bool {
        text.range(of: #"^[^@\s]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$"#, options: .regularExpression) != nil
    }

    struct Summary {
        var ready: [String]
        var skipped: [(name: String, reason: String)]
        var text: String
    }

    /// Who would be invited, and why the others would not, for the Publish sheet.
    static func summary(for gallery: Gallery) -> Summary {
        var ready: [String] = [], skipped: [(name: String, reason: String)] = []
        for p in gallery.profiles {
            if p.email.isEmpty { skipped.append((p.name, "no email")) }
            else if !isEmail(p.email) { skipped.append((p.name, "email not valid")) }
            else if p.pin.isEmpty && p.linkToken.isEmpty { skipped.append((p.name, "no PIN or link")) }
            else { ready.append(p.name) }
        }
        var lines = ["Invitations are not sent: LightTable does not send any yet, so publishing emails no one."]
        if !ready.isEmpty { lines.append("Would be invited: \(ready.joined(separator: ", ")).") }
        if !skipped.isEmpty { lines.append("Not invited: " + skipped.map { "\($0.name) (\($0.reason))" }.joined(separator: ", ") + ".") }
        lines.append("Invitation wording: \(Placeholder.marker).")
        return Summary(ready: ready, skipped: skipped, text: lines.joined(separator: " "))
    }
}
