# tools

Helpers that are not part of the app build.

- `lightroom/`: a Lightroom Classic plugin for handing photos between Lightroom and LightTable. Install it with `lightroom/install-plugin.sh` while Lightroom Classic is closed.
- `lighttable_ring_icon.py`: draws the Mac app icon ([../docs/icon/README.md](../docs/icon/README.md)).
- `make-app-icon.swift`: draws the LightTable Mobile icon.
- `make-test-photoshoot.py`, `make-test-card.py`: make throwaway test photoshoots and fake camera cards from generated images, never real photos.
- `make-test-app-fixture.py`: rebuilds `~/LightTable-samples/lt-test-app` (the flip, spots, gradient and CR2 originals that `TestAppFixtureTests` and the on-screen checklist use). Run `python3 tools/make-test-app-fixture.py`; it refuses a folder that is already there and not empty.
