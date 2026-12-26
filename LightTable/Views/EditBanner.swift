//
//  EditBanner.swift
//  LightTable
//
//  S3a step 4: the editing panel's one banner row, a fixed height whether or not there is a banner, so the sliders
//  never move. A refused save shows here with Keep Mine and Load Theirs (EditPanel.banner); Load Theirs asks first.
//

import SwiftUI

struct EditBanner: View {
    let banner: EditPanel.Banner?
    let keepMine: () -> Void
    let loadTheirs: () -> Void

    var body: some View {
        Group {
            if let banner {
                VStack(alignment: .leading, spacing: 6) {
                    Text(banner.message).font(.system(size: 11, weight: .semibold)).lineLimit(2)
                    HStack(spacing: 8) {
                        Button(EditWords.keepMine, action: keepMine).hoverMessage(EditWords.keepMineHelp)
                        Button(EditWords.loadTheirs, action: loadTheirs).hoverMessage(EditWords.loadTheirsHelp)
                        Spacer(minLength: 0)
                    }
                    .controlSize(.small)
                    .focusable(false)
                    Text(banner.note).font(.system(size: 10)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
                .padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color.orange.opacity(0.22), in: RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous))
                .hoverMessage(banner.message + " " + banner.note)
            } else {
                Color.clear
            }
        }
        .frame(height: EditPanel.bannerHeight)
    }
}
