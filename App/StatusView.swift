// Floppy Emu Sync · Copyright (c) 2026 Kevin Altree · SPDX-License-Identifier: MIT
import SwiftUI

/// Live status at the top of the menu: the current step (with a progress bar
/// and the file being copied), or the result of the last run, including any
/// files the fragmentation check flagged.
struct StatusView: View {
    @ObservedObject var c: Controller
    static let width: CGFloat = 320
    private static let maxReportLines = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                icon
                Text(c.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            }
            if let s = c.subtitle {
                Text(s).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if c.busy, let f = c.fraction {
                ProgressView(value: f).controlSize(.small)
                if let file = c.currentFile {
                    Text(file).font(.system(size: 10).monospaced()).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            if c.phase == .failure, !c.report.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(c.report.prefix(Self.maxReportLines), id: \.self) {
                        Text($0).font(.system(size: 10).monospaced())
                            .lineLimit(1).truncationMode(.middle)
                    }
                    if c.report.count > Self.maxReportLines {
                        Text("…and \(c.report.count - Self.maxReportLines) more (see Show Log)")
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(width: Self.width, alignment: .leading)
    }

    @ViewBuilder private var icon: some View {
        switch c.phase {
        case .success: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failure: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .approval: Image(systemName: c.touchID == .ready ? "touchid" : "lock.fill").foregroundStyle(.secondary)
        case .working: Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.secondary)
        default: Image(systemName: "sdcard").foregroundStyle(.secondary)
        }
    }
}
