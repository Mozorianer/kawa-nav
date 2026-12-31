import CoreTransferable
import KawaNavCore
import SwiftUI
import UniformTypeIdentifiers

/// The dash test: the rider sends symbols, arrows, texts and bytes to the dash by hand, says what it shows
/// and shares the log of it. The way to find out what a dash can do beyond what Rideology uses.
struct DashLabView: View {
    @EnvironmentObject private var bike: BikeSession
    @State private var text = "♪ Song"
    @State private var hex = ""
    @State private var repeating = false
    @State private var refused: LocalizedStringKey?
    @State private var note = ""
    @State private var showLog = false
    @FocusState private var typing: Bool

    private var ready: Bool { BikeSession.demo || (bike.state == .ready && bike.standing) }

    var body: some View {
        Form {
            Section {
                Toggle("Test mode", isOn: $bike.lab.on).disabled(!ready && !bike.lab.on)
            } footer: {
                if ready {
                    Text("The dash then shows what you pick here instead of the navigation. Test at a standstill: it ends by itself as soon as you ride.")
                } else {
                    Text("Switch the ignition on and stand still: the bike has to be connected.")
                }
            }
            Group {
                icons
                arrow
                texts
                bytes
            }
            .disabled(!bike.lab.on)
            Section {
                LabeledContent("Cruise control") {
                    switch (bike.live.cruiseReady, bike.live.cruiseWorking) {
                    case (nil, _): Text(verbatim: "–")
                    case (_, true?): Text("Working")
                    case (true?, _): Text("On")
                    default: Text("Off")
                    }
                }
                Toggle("Log everything the bike sends", isOn: $bike.lab.everything).disabled(!bike.lab.on)
                Button("Show the log") { showLog = true }
                ShareLink(item: LogExport(text: bike.logText), preview: SharePreview("KawaNav log")) {
                    Label("Share the log", systemImage: "square.and.arrow.up")
                }
            } header: {
                Text("Log")
            } footer: {
                Text("Probably only the button of the cruise control reaches the app: its state is above and changes with it. For the others: log everything, press one button, note which one, wait a few seconds, then the next. The chassis number is never logged.")
            }
        }
        .navigationTitle("Dash test")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { typing = false }
            }
        }
        .safeAreaInset(edge: .bottom) { if bike.lab.on { seen } }
        .sheet(isPresented: $showLog) { LogSheet() }
        .onDisappear { if !showLog { bike.lab = LabDash() } }
    }

    // MARK: what the rider sees

    private var seen: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(verbatim: bike.labSent ?? "–").font(.system(.footnote, design: .monospaced)).lineLimit(2)
                Spacer()
                switch bike.labAnswer {
                case nil: Text("No answer yet").foregroundStyle(Theme.inkSecondary)
                case "0": Text("Accepted").foregroundStyle(Theme.accentText)
                case let code?: Text("Refused (\(code))").foregroundStyle(Theme.danger)
                }
            }
            .font(.footnote.bold())
            HStack {
                TextField("What does the dash show?", text: $note).focused($typing).textFieldStyle(.roundedBorder)
                    .onSubmit(write)
                Button("Note", action: write).buttonStyle(.borderedProminent).foregroundStyle(Theme.onAccent)
                    .disabled(note.trimmingCharacters(in: .whitespaces).isEmpty)
                Button { bike.labNote("visible") } label: { Image(systemName: "eye") }
                    .buttonStyle(.bordered).accessibilityLabel(Text("I see it"))
                Button { bike.labNote("nothing to see") } label: { Image(systemName: "eye.slash") }
                    .buttonStyle(.bordered).accessibilityLabel(Text("Nothing to see"))
            }
        }
        .padding(12)
        .background(.bar)
    }

    private func write() {
        let words = note.trimmingCharacters(in: .whitespaces)
        if !words.isEmpty { bike.labNote(words) }
        note = ""
        typing = false
    }

    // MARK: icons

    private func notice(_ category: Int) -> Binding<Bool> {
        Binding { bike.lab.notices.contains(category) } set: { on in
            if on { bike.lab.notices.insert(category) } else { bike.lab.notices.remove(category) }
        }
    }

    /// Apple's names of the notice categories; none of them showed on a Z900 2026.
    private static let kinds = ["Other", "Call", "Missed call", "Voicemail", "Social", "Schedule", "Email", "News",
                                "Health", "Finance", "Location", "Entertainment"]

    private var icons: some View {
        Section {
            Toggle("Call", isOn: notice(DashLab.call))
            Toggle("Message", isOn: notice(DashLab.message))
            Picker("Phone battery", selection: $bike.lab.battery) {
                Text("As it is").tag(Int?.none)
                Text("Low").tag(Int?.some(0))
                ForEach(1...3, id: \.self) { Text("\($0) bars").tag(Int?.some($0)) }
                Text("Charging").tag(Int?.some(9))
                Text("Off").tag(Int?.some(15))
            }
            Picker("Headset", selection: $bike.lab.headset) {
                Text("As it is").tag(Int?.none)
                Text("Off").tag(Int?.some(0))
                Text("On").tag(Int?.some(1))
                Text("Blinking").tag(Int?.some(2))
            }
            Picker("Voice control", selection: $bike.lab.voice) {
                Text("Off").tag(0)
                Text("Waiting").tag(1)
                Text("Listening").tag(2)
                Text("Working").tag(3)
            }
            Picker("Recording", selection: $bike.lab.recording) {
                Text("Off").tag(0)
                Text("On").tag(1)
                Text("Paused").tag(2)
            }
            DisclosureGroup("Untried notices") {
                ForEach(DashLab.categories.filter { $0 != DashLab.call && $0 != DashLab.message }, id: \.self) { c in
                    Toggle(isOn: notice(c)) { Text(verbatim: "\(c) \(Self.kinds[c])") }
                }
            }
        } header: {
            Text("Symbols")
        }
    }

    // MARK: arrow

    private var arrow: some View {
        Section {
            Toggle("Show an arrow", isOn: $bike.lab.arrow)
            Stepper(value: $bike.lab.turn, in: 0...LabDash.lastTurn) {
                LabeledContent("Symbol \(bike.lab.turn)") { Text(verbatim: bike.lab.turnName) }
            }
            Toggle("Go through all symbols", isOn: Binding { bike.lab.walking } set: { on in
                bike.lab.walking = on
                if on { bike.lab.arrow = true }
            })
            LabeledContent("Distance") {
                TextField("Distance", value: $bike.lab.metres, format: .number.grouping(.never))
                    .keyboardType(.numberPad).multilineTextAlignment(.trailing).focused($typing)
            }
            Picker("Unit", selection: $bike.lab.unit) {
                Text(verbatim: "m").tag(KawaProtocol.Unit.m)
                Text(verbatim: "km").tag(KawaProtocol.Unit.km)
                Text(verbatim: "mi").tag(KawaProtocol.Unit.mile)
                Text(verbatim: "ft").tag(KawaProtocol.Unit.ft)
                Text(verbatim: "yd").tag(KawaProtocol.Unit.yd)
                Text("None").tag(KawaProtocol.Unit.none)
            }
            Picker("Status", selection: $bike.lab.flag) {
                Text("Navigating").tag(KawaProtocol.Flag.navigating)
                Text("New route").tag(KawaProtocol.Flag.rerouting)
                Text("Arrived").tag(KawaProtocol.Flag.arrived)
            }
        } header: {
            Text("Arrow")
        } footer: {
            Text("On a Z900 2026, every symbol from 42 on is a pin with a star. Going through them shows each for three seconds, with its number as the distance, so a video of the dash is all you need.")
        }
    }

    // MARK: texts

    private var texts: some View {
        Section {
            TextField("Text", text: $text).focused($typing).autocorrectionDisabled()
            Picker("Send it as", selection: $bike.lab.way) {
                Text("Turn frame, text").tag(DashLab.TextWay.turnText)
                Text("Turn frame, data").tag(DashLab.TextWay.turnData)
                Text("Phone name").tag(DashLab.TextWay.phoneName)
            }
            Button("Send the text") {
                typing = false
                if bike.lab.way == .phoneName {
                    bike.lab.named = true
                    bike.labSend(KawaProtocol.phoneNameFrame(text), "phone name \"\(text)\"")
                } else {
                    var lab = bike.lab
                    lab.arrow = true
                    lab.text = text
                    bike.lab = lab
                }
            }
            .disabled(text.isEmpty)
            if bike.lab.text != nil {
                Button("Take the text away") { bike.lab.text = nil }
            }
        } header: {
            Text("Street name or song")
        } footer: {
            Text("A Z900 2026 accepts these but shows no text. The turn frame has room for eight characters.")
        }
    }

    // MARK: bytes

    private var bytes: some View {
        Section {
            TextField(text: $hex, prompt: Text(verbatim: "14 08 00 FF FF …")) { Text("Bytes") }
                .font(.system(.body, design: .monospaced)).autocorrectionDisabled()
                .textInputAutocapitalization(.characters).focused($typing)
            Button("Take over the last arrow") { hex = KawaProtocol.hex(bike.lab.arrowFrame) }
            Toggle("Send every second", isOn: $repeating)
            Button("Send the bytes", action: sendBytes).disabled(hex.isEmpty)
            if bike.lab.repeated != nil {
                Button("Stop sending") { bike.lab.repeated = nil }
            }
            if let refused { Text(refused).font(.footnote).foregroundStyle(Theme.danger) }
        } header: {
            Text("Raw bytes")
        } footer: {
            Text("Hexadecimal. Allowed is what only shows something (0B, 12, 13, 14) and the questions the app asks anyway. Pairing and riding settings are locked.")
        }
    }

    private func sendBytes() {
        typing = false
        let frame = KawaProtocol.parseHex(hex)
        switch DashLab.refusal(frame) {
        case .notHex: refused = "That is not hexadecimal: two digits for each byte."
        case .tooLong: refused = "Too long: 45 bytes at most."
        case .pairing: refused = "Locked: 0A deletes every phone the bike knows."
        case .write: refused = "Locked: that would change the bike's settings."
        case .unknown: refused = "Locked: nobody knows what this one does to the bike."
        case nil:
            refused = nil
            guard let frame else { return }
            var lab = bike.lab
            lab.arrow = false // it would be gone again within a second
            lab.repeated = repeating ? frame : nil
            bike.lab = lab
            bike.labSend(frame, "bytes")
        }
    }
}

/// The log as a text file, written when it is shared.
struct LogExport: Transferable {
    let text: () -> String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { log in
            let day = Date().formatted(.iso8601.year().month().day())
            let url = URL.temporaryDirectory.appending(path: "\(day)-kawanav.log.txt")
            try await MainActor.run { log.text() }.write(to: url, atomically: true, encoding: .utf8)
            return SentTransferredFile(url)
        }
    }
}

/// The link's log: what was sent and what came back. English, like the Android app's. A row for each line:
/// one text of hundreds of lines is taller than iOS can draw and stayed blank.
struct LogSheet: View {
    @EnvironmentObject private var bike: BikeSession
    @Environment(\.dismiss) private var dismiss
    @State private var clearing = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(bike.logLines.enumerated().reversed()), id: \.offset) { _, line in
                        Text(verbatim: line).font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .textSelection(.enabled)
                .padding(12)
            }
            .navigationTitle("Log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    ShareLink(item: LogExport(text: bike.logText), preview: SharePreview("KawaNav log"))
                    Button("Delete the log", systemImage: "trash") { clearing = true }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .confirmationDialog("Delete the log?", isPresented: $clearing, titleVisibility: .visible) {
                Button("Delete the log", role: .destructive) { bike.clearLog() }
            }
        }
    }
}
