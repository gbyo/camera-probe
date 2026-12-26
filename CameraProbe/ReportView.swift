import CameraProbeKit
import SwiftUI

struct ReportView: View {
    enum Tab: String, CaseIterable { case overview = "Overview", settings = "All Settings", photo = "Latest Photo" }
    let report: CameraReport
    @State private var tab = Tab.overview

    private var tabs: [Tab] {
        Tab.allCases.filter {
            switch $0 {
            case .overview: true
            case .settings: !report.properties.isEmpty
            case .photo: !report.photo.isEmpty
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if tabs.count > 1 {
                Picker("View", selection: $tab) { ForEach(tabs, id: \.self) { Text($0.rawValue) } }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    .padding(.vertical, 12)
            }
            switch tab {
            case .overview: Overview(report: report)
            case .settings: SettingsTable(properties: report.properties)
            case .photo:
                Table(report.photo) {
                    TableColumn("Tag") { Text(Self.spaced($0.tag)) }
                    TableColumn("Value") { Text($0.value).textSelection(.enabled) }
                }
            }
        }
    }

    static func spaced(_ s: String) -> String {
        s.replacingOccurrences(of: "([a-z])([A-Z0-9])", with: "$1 $2", options: .regularExpression)
    }
}

private struct Overview: View {
    let report: CameraReport

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GlassEffectContainer(spacing: 16) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 16)], spacing: 16) {
                        ForEach(report.counters) { c in
                            Card(c.label, "camera.shutter.button", c.valueText, detail: detail(c), tint: .accentColor)
                        }
                        if let b = report.battery { Card("Battery", "battery.75percent", b) }
                        if let c = report.clock {
                            Card("Clock", "clock", c.summary, detail: "Camera says \(c.cameraTime)",
                                 tint: abs(c.offsetSeconds) >= 60 ? .orange : nil)
                        }
                        ForEach(report.storage) { s in
                            Card(s.name, "sdcard", "\(bytes(s.freeBytes)) free",
                                 detail: "of \(bytes(s.capacityBytes))" + (s.freeImages.map { ", about \($0.formatted()) photos" } ?? ""))
                        }
                    }
                }
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 20, verticalSpacing: 9) {
                    row("Maker", report.manufacturer)
                    row("Model", report.model)
                    row("Lens", report.lens ?? "")
                    row("Serial number", report.serial)
                    row("Firmware", report.firmware)
                }
                .padding(.top, 4)
                ForEach(report.notes, id: \.self) { note in
                    Label(note, systemImage: "info.circle").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func detail(_ c: Counter) -> String {
        switch c.precision {
        case .exact: c.source
        case .roundedUp(let step): "\((max(0, c.value - step) + 1).formatted()) to \(c.value.formatted())"
        }
    }

    private func bytes(_ n: UInt64) -> String { Int64(clamping: n).formatted(.byteCount(style: .file)) }

    @ViewBuilder private func row(_ label: String, _ value: String) -> some View {
        if !value.isEmpty {
            GridRow {
                Text(label).foregroundStyle(.secondary)
                Text(value).textSelection(.enabled)
            }
        }
    }
}

private struct Card: View {
    let title: String, symbol: String, value: String, detail: String?, tint: Color?

    init(_ title: String, _ symbol: String, _ value: String, detail: String? = nil, tint: Color? = nil) {
        (self.title, self.symbol, self.value, self.detail, self.tint) = (title, symbol, value, detail, tint)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            Text(value).font(.title.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            Text(detail ?? " ").font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(tint.map { .regular.tint($0.opacity(0.18)) } ?? .regular, in: .rect(cornerRadius: 18))
        .accessibilityElement(children: .combine)
    }
}

private struct SettingsTable: View {
    let properties: [PropertyRecord]
    @State private var search = ""
    @State private var group = "All"
    @State private var selection: PropertyRecord.ID?
    @State private var order = [KeyPathComparator(\PropertyRecord.name)]

    private var rows: [PropertyRecord] {
        properties.filter { p in
            (group == "All" || p.group == group)
                && (search.isEmpty || [p.name, p.value, p.codeText].contains { $0.localizedCaseInsensitiveContains(search) })
        }.sorted(using: order)
    }

    var body: some View {
        Table(rows, selection: $selection, sortOrder: $order) {
            TableColumn("Setting", value: \.name).width(min: 160, ideal: 220)
            TableColumn("Value", value: \.value) { Text($0.value).textSelection(.enabled) }.width(min: 140, ideal: 240)
            TableColumn("Group", value: \.group).width(min: 90, ideal: 130)
            TableColumn("Code", value: \.code) { Text($0.codeText).monospaced().foregroundStyle(.secondary) }.width(70)
        }
        .overlay { if rows.isEmpty { ContentUnavailableView.search(text: search) } }
        .searchable(text: $search, prompt: "Search settings")
        .toolbar {
            ToolbarItem {
                Picker("Group", selection: $group) {
                    Text("All Groups").tag("All")
                    ForEach(Set(properties.map(\.group)).sorted(), id: \.self) { Text($0).tag($0) }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let p = properties.first(where: { $0.id == selection }), p.rawHex != nil || p.allowed != nil {
                VStack(alignment: .leading, spacing: 6) {
                    Text(p.name).font(.headline)
                    if let a = p.allowed { Text("Choices: \(a)").lineLimit(3) }
                    if let h = p.rawHex { Text(h).font(.caption.monospaced()).lineLimit(5).foregroundStyle(.secondary) }
                }
                .textSelection(.enabled)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassEffect(in: .rect(cornerRadius: 16))
                .padding(12)
            }
        }
    }
}
