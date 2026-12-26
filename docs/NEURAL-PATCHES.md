# The neural patch folder

A photo that has neural heals has a hidden folder beside its XMP sidecar: `.<stem>.lt-patches/`. For `IMG_0142.CR3` and `IMG_0142.xmp` it is `.IMG_0142.lt-patches/`. Inside, one PNG per heal stroke, named by the stroke's id: `<uuid>.png`. Each is RGBA with straight alpha: the filled pixels for that stroke.

The strokes themselves (where you painted, the settings they were made over) are in the XMP, in `lt:neuralStrokes`. The PNG is only the filled pixels. The original photo is never changed.

## Who writes it

Only LightTable's neural heal brush. It writes a patch to a temporary name and moves it into place with an exclusive rename, so it never replaces a file that is already there. Redo fill makes a new stroke id and so a new file.

## What is safe

- Copy or back up the folder together with the photo and its XMP. Keep all three together; the XMP without the folder shows its heals as missing, and export refuses until they are back.
- Do not edit, rename or add files in it.
- Older LightTable builds do not know the folder and leave it alone.

## What the app never does

- It never overwrites a patch.
- It never deletes a patch. Clean Up RAW Workbench, Batch delete and Remove photoshoot move the whole folder to the Trash, after its XMP.
- It never writes a README or any other file into your photo folders.

A PNG that no stroke names (an orphan, for example after you undo a heal) is only noticed, never removed.
