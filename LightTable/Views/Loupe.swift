//
//  Loupe.swift
//  LightTable
//
//  One photo at a time, filling the window, for the cull: the arrows move through what the grid was showing when it
//  opened, 0 to 5 rate, P picks, X rejects, U clears the flag, Esc (or Space or Return) closes. Delete does nothing here:
//  it is only ever a way Back, and Back from a photo is not what Delete should mean. The image is decoded at screen
//  size off the main thread, the grid thumbnail standing in until it arrives, and the neighbours are made ready
//  ahead.
//

import SwiftUI

struct Loupe: View {
    @Bindable var gallery: Gallery
    @Binding var state: LoupeState?
    var photoBomb: PhotoBombAction = .none
    /// E2: Export Photo… for the photo on screen.
    var exportPhotos: ([URL]) -> Void = { _ in }
    @Environment(Library.self) private var library: Library?
    @FocusState private var focused: Bool

    private var photos: [Photo] { state?.photos ?? [] }
    private var index: Int { photos.firstIndex { $0.id == state?.current } ?? 0 }
    private var photo: Photo? { photos.indices.contains(index) ? photos[index] : nil }

    var body: some View {
        ZStack {
            Theme.loupe.ignoresSafeArea()
            if let photo {
                LoupeImage(url: photo.url, hidden: library?.hidesInPublicMode(photo, in: gallery) ?? false)
                    .contextMenu {
                        if photoBomb.shown {
                            let why = photoBomb.unavailable([photo.id])
                            Button(PhotoBomb.title) { photoBomb.send([photo.id]) }.disabled(why != nil)
                            if let why { Text(why) }
                            Divider()
                        }
                        Button(ExportWords.menuItem) { exportPhotos([photo.url]) }
                    }
                    .padding(.horizontal, 76)
                    .padding(.top, 60)
                    .padding(.bottom, 96)
            }
            HStack {
                arrow("chevron.left", help: "Previous photo (←)", enabled: index > 0) { step(-1) }
                Spacer()
                arrow("chevron.right", help: "Next photo (→)", enabled: index < photos.count - 1) { step(1) }
            }
            .padding(.horizontal, 18)
            VStack(spacing: 0) {
                header
                Spacer()
                if let photo { controls(for: photo) }
            }
        }
        .environment(\.colorScheme, .dark)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear { focused = true }
        .focusedSceneValue(\.loupeCommands, StepCommands(previous: index > 0 ? { step(-1) } : nil,
                                                         next: index < photos.count - 1 ? { step(1) } : nil))
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            step(press.key == .leftArrow || press.key == .upArrow ? -1 : 1)
            return .handled
        }
        .onKeyPress(keys: [.escape, .space, .return]) { _ in
            state = nil
            return .handled
        }
        // Taken, so it neither closes the loupe nor reaches anything behind it. Both spellings of Backspace: SwiftUI's
        // .delete, and the character the key sends. BackKeyMonitor takes a plain Backspace first (stopsInLoupe), so this
        // is only a second guard.
        .onKeyPress(keys: [.delete, KeyEquivalent("\u{7F}")]) { _ in .handled }
        .onKeyPress(phases: .down) { press in
            guard let photo, press.modifiers.subtracting([.shift, .numericPad]).isEmpty else { return .ignored }
            let key = press.characters.lowercased()
            if let digit = Int(key), (0...5).contains(digit) {
                gallery.setRating(digit, for: [photo.id])
            } else if key == "p" {
                gallery.toggleFlag(.pick, for: [photo.id])
            } else if key == "x" {
                gallery.toggleFlag(.reject, for: [photo.id])
            } else if key == "u" {
                gallery.clearFlag(for: [photo.id])
            } else {
                return .ignored
            }
            return .handled
        }
        .task(id: state?.current) {
            for offset in [1, -1, 2] {
                let i = index + offset
                if photos.indices.contains(i) { _ = await Thumbnails.large(for: photos[i].url) }
            }
        }
    }

    private func step(_ by: Int) {
        let next = index + by
        guard photos.indices.contains(next) else { return }
        state?.current = photos[next].id
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(photo?.name ?? "").font(.system(size: 13, weight: .semibold))
                if let set = photo?.set, !set.isEmpty {
                    Text(set.replacingOccurrences(of: "/", with: " / ")).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if let chip = photoBomb.chip(photo.flatMap { gallery.photoBombStatus[$0.id] }) {
                    PhotoBombChip(chip: chip, size: 10.5).padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text("\(index + 1) of \(photos.count)").font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
            Button(ExportWords.export) { if let photo { exportPhotos([photo.url]) } }
                .buttonStyle(.bordered).disabled(photo == nil).help(ExportWords.railHelp)
            Button {
                state = nil
            } label: {
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.1), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Back to the grid (Esc)")
            .navigationTag("loupe.close")
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .foregroundStyle(.white)
        .padding(.leading, 18)
        .padding(.trailing, 18)
        .frame(height: 52)
    }

    private func controls(for photo: Photo) -> some View {
        let mark = gallery.mark(photo.id)
        return VStack(spacing: 10) {
            HStack(spacing: 14) {
                Text("Rate this photo").font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1).fixedSize()
                HStack(spacing: 4) {
                    ForEach(1...5, id: \.self) { star in
                        Button {
                            gallery.setRating(mark.rating == star ? 0 : star, for: [photo.id])
                        } label: {
                            GlitchStar(filled: star <= mark.rating, size: 14,
                                       colour: star <= mark.rating ? Color.white : Color.white.opacity(0.35))
                                .frame(width: 22, height: 26)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(mark.rating == star ? "Clear the rating (0)" : "Rate \(star) star\(star == 1 ? "" : "s") (\(star))")
                    }
                }
                Rectangle().fill(Color.white.opacity(0.15)).frame(width: 1, height: 20)
                flagButton("Pick", systemImage: mark.flag == .pick ? "flag.fill" : "flag", on: mark.flag == .pick, tint: Theme.accent) {
                    gallery.toggleFlag(.pick, for: [photo.id])
                }
                .help(mark.flag == .pick ? "Unpick (P)" : "Pick (P)")
                flagButton("Reject", systemImage: "xmark", on: mark.flag == .reject, tint: Theme.reject) {
                    gallery.toggleFlag(.reject, for: [photo.id])
                }
                .help(mark.flag == .reject ? "Unreject (X)" : "Reject (X)")
                if photoBomb.shown {
                    Rectangle().fill(Color.white.opacity(0.15)).frame(width: 1, height: 20)
                    let why = photoBomb.unavailable([photo.id])
                    flagButton(PhotoBomb.title, systemImage: "square.and.arrow.up", on: false, tint: Theme.accent) {
                        photoBomb.send([photo.id])
                    }
                    .disabled(why != nil)
                    .opacity(why == nil ? 1 : 0.5)
                    .help(why ?? "Open this photo's original file in PhotoBomb")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: ChromeStyle.chipCorner, style: .continuous))
            Text("← → move · 0–5 rate · P pick · X reject · U clear flag · Esc closes")
                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.4))
        }
        .padding(.bottom, 20)
    }

    private func flagButton(_ title: String, systemImage: String, on: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(on ? .white : .white.opacity(0.6))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(on ? tint.opacity(0.85) : .clear, in: RoundedRectangle(cornerRadius: ChromeStyle.chipCorner, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: ChromeStyle.chipCorner, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func arrow(_ symbol: String, help: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white.opacity(enabled ? 0.8 : 0.15))
                .frame(width: 44, height: 44)
                .background(Color.white.opacity(enabled ? 0.1 : 0.03), in: Circle())
                .frame(width: 56, height: 96)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
    }
}

private struct LoupeImage: View {
    let url: URL
    /// PUBLIC-BLUR: by the gallery's marks for this photo (Loupe).
    var hidden = false
    /// Never drawn for another photo: `hidden` is this one's.
    @State private var picture: FilePicture?

    private var cached: NSImage? { Thumbnails.cachedLarge(url) ?? Thumbnails.cached(url) }

    var body: some View {
        Group {
            if let image = picture.image(of: url) ?? cached {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .publicBlur(hidden: hidden)
                    .shadow(color: .black.opacity(0.5), radius: ChromeStyle.hoverShadowRadius, y: 2)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: url) {
            let url = url
            picture = cached.map { FilePicture(file: url, image: $0) }
            let large = await Thumbnails.large(for: url)
            picture = .landed(large, for: url, over: picture, cancelled: Task.isCancelled)
        }
    }
}
