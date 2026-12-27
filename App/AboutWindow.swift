// Floppy Emu Sync · Copyright (c) 2026 Kevin Altree · SPDX-License-Identifier: MIT
// About window. Replaces the standard About panel, whose credits area is a
// small fixed-size scroll view; this one sizes itself to fit all the text.

import AppKit
import SwiftUI

struct AboutView: View {
    let volumeName: String
    private let info = Bundle.main.infoDictionary ?? [:]

    private var name: String { info["CFBundleName"] as? String ?? "Floppy Emu Sync" }
    private var version: String { info["CFBundleShortVersionString"] as? String ?? "?" }
    private var build: String { info["CFBundleVersion"] as? String ?? "?" }
    private var author: String { info["FESAuthor"] as? String ?? "" }
    private var copyright: String { info["NSHumanReadableCopyright"] as? String ?? "" }

    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            VStack(spacing: 4) {
                Text(name).font(.title2.bold())
                Text("Version \(version) (\(build))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            VStack(spacing: 10) {
                Text("A menu bar app that keeps a Floppy Emu SD card in sync with a folder on your Mac. When the \(volumeName) card is inserted it asks for Touch ID, erases the card as FAT32, copies your Disk Library onto it one file at a time so nothing is fragmented, then reads the card's file table directly to prove every disk image is contiguous.")
                Text("Created by \(author). Open source under the MIT License.")
                Text("Floppy Emu is made by Big Mess o' Wires. This app is an independent tool and isn't affiliated with them.")
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            Text(copyright)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 28)
        .padding(.top, 24)
        .padding(.bottom, 22)
        .frame(width: 420)
    }
}

final class AboutWindowController {
    private var window: NSWindow?

    func show(volumeName: String) {
        if window == nil {
            let host = NSHostingController(rootView: AboutView(volumeName: volumeName))
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.setContentSize(host.view.fittingSize)
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
