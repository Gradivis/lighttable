# Originals stay local; the server gets web variants only

Full-resolution originals never leave the Finals folder by default. The server receives only the 800, 1200 and 2000 px webp variants, and a full-size file is uploaded only for a gallery where downloads are switched on. We rejected always uploading originals: it multiplies disk and bandwidth on shared hosting and widens the leak risk if a gallery password is shared. The cost is that enabling full-size downloads on a gallery triggers an upload at that point.

Superseded in part (2026-11-07): full-size files are no longer uploaded at all; they are shared from Proton Drive by link. See ADR 0006.
