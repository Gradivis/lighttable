# Signing

`project.yml` names the maintainer's signing identity, `Apple Development: info@gradivis.com` (Team ID `CFWYNR2SLG`). To build LightTable yourself you do not need it:

- **Debug**: pass `LT_DEBUG_SIGN_IDENTITY=-` to `xcodebuild`, which signs ad hoc ([BUILDING.md](BUILDING.md)).
- **Release**: pass a `CODE_SIGN_IDENTITY` of your own.
- **Tests**: the unit-test bundle has no host app and is always ad hoc.

## Why a Team ID identity

LightTable keeps gallery PINs, links and server keys in the Keychain. macOS ties "Always Allow" to the app's signature. A build signed with a Team ID keeps the same signature from build to build, so each item asks once. An ad hoc or self-signed build looks new every time, so the Keychain asks again after each rebuild. Debug and Release have different bundle ids, so each asks once of its own.

`scripts/install-mac.sh` and `scripts/release-install.sh` are the maintainer's install scripts: they refuse to install a build that is not signed with that team.
