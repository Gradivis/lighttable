# The PHP display engine stays, behind a written contract

The web side that clients see stays PHP, improved in place from its existing code, because it runs on any shared host, needs no long-running process, and already has consent and release gating that work. Nothing about the product forces a different language. We write the contract between the Mac app and the engine down in `docs/CONTRACT.md` so the engine can be swapped later without touching the app.
