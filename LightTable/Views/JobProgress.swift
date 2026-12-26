//
//  JobProgress.swift
//  LightTable
//
//  JOBS1: the one progress style for background jobs (BackgroundJobs.swift). A 2 pt line along the top of the window
//  (under the top bar) shows how far the first job is, and a small pill in the top bar names it with its step, with
//  Stop where the job has one; with several running, "+N" lists them all. A job that blocks the person (the Export
//  sheet) shows the same line and words in its sheet instead (JobFocus).
//

import SwiftUI

/// The 2 pt line: the job's share of the width, or a quiet full line when it does not know how far it is.
struct JobLine: View {
    let fraction: Double?

    static let height: CGFloat = 2

    var body: some View {
        GeometryReader { proxy in
            Rectangle()
                .fill(Theme.accent.opacity(fraction == nil ? 0.35 : 1))
                .frame(width: proxy.size.width * (fraction ?? 1))
        }
        .frame(height: Self.height)
        .animation(.linear(duration: 0.2), value: fraction)
        .accessibilityHidden(true)
    }
}

/// The job's name, its step and Stop, in one line.
private struct JobWordsRow: View {
    let job: BackgroundJob

    var body: some View {
        HStack(spacing: 6) {
            Text(job.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
            // Stop first, the changing text after it in a fixed width, so the link never moves as the text changes.
            if let stop = job.stop {
                Button(JobWords.stop) { stop.run() }
                    .buttonStyle(.link)
                    .disabled(!stop.enabled)
                    .help(stop.help)
            }
            Text(job.step).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                .frame(width: PhotoshootIngestWords.statusWidth, alignment: .leading)
        }
        .font(.system(size: 11))
        .accessibilityElement(children: .contain)
    }
}

/// The top bar's pill: the first job running, and "+N" for the rest.
struct JobsPill: View {
    let jobs: [BackgroundJob]

    var body: some View {
        if let first = jobs.first {
            HStack(spacing: 8) {
                JobWordsRow(job: first)
                if jobs.count > 1 {
                    Menu {
                        ForEach(jobs) { job in
                            Section(job.name) {
                                Text(job.step)
                                if let stop = job.stop {
                                    Button(JobWords.stop) { stop.run() }.disabled(!stop.enabled)
                                }
                            }
                        }
                    } label: {
                        Text(JobWords.more(jobs.count - 1)).font(.system(size: 11, weight: .semibold)).monospacedDigit()
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(JobWords.moreHelp)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 24)
            .frame(maxWidth: 340)
            .background(Theme.raised, in: Capsule())
            .fixedSize(horizontal: false, vertical: true)
            .navigationTag("jobs.pill")
        }
    }
}

/// A job that blocks the person, in its own sheet: the same line and words.
struct JobFocus: View {
    let job: BackgroundJob

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            JobLine(fraction: job.fraction).clipShape(Capsule())
            JobWordsRow(job: job)
        }
        .navigationTag("jobs.focus")
    }
}
