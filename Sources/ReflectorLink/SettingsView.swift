import AppCore
import DStarCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    private let modules = (65...90).map { String(UnicodeScalar(UInt8($0))) }

    var body: some View {
        @Bindable var model = model
        TabView {
            Form {
                Section {
                    TextField("Callsign", text: Binding(
                        get: { model.settings.callsign },
                        set: { model.settings.callsign = String($0.uppercased().filter { !$0.isWhitespace }.prefix(8)) }))
                        .font(.body.monospaced())
                    Picker("Gateway module", selection: $model.settings.module) {
                        ForEach(modules, id: \.self) { Text($0).tag($0) }
                    }
                } header: {
                    Text("Station")
                } footer: {
                    Text("Your callsign identifies the link (RPT1 \"\(Text.pad(model.settings.callsign, 7))\(model.settings.module)\"); the MY call of each transmission comes from the radio.")
                }
                Section("Network") {
                    Toggle("Use DExtra for XRF reflectors", isOn: $model.settings.xrfUseDExtra)
                    Text("XLX-based XRFs also accept D-Plus; classic XRF servers need DExtra (port 30001).")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("Fill lost network frames with silence", isOn: $model.settings.fillLostFrames)
                    Toggle("Look up names on radioid.net", isOn: $model.lookupNames)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("General", systemImage: "gearshape") }

            Form {
                Section("Serial / USB") {
                    Toggle("Raise DTR and RTS on open", isOn: $model.raiseDTR)
                    Text("On by default, like pyserial and DroidStar. Turn off to leave them low.")
                        .font(.caption).foregroundStyle(.secondary)
                    TextField("Frequency sent with SET_FREQ (Hz)", value: $model.settings.frequencyHz, format: .number.grouping(.never))
                }
                Section("Feedback on the radio") {
                    Toggle("Spoken link announcements", isOn: $model.settings.announcements)
                    Toggle("Confirmation burst after you unkey", isOn: $model.settings.confirmTX)
                }
                Section("Bluetooth") {
                    Stepper("DCS/XLX TX prebuffer: \(model.settings.bluetoothPrebufferMs) ms",
                            value: $model.settings.bluetoothPrebufferMs, in: 0...1000, step: 100)
                    Text("Bluetooth delivers frames in bursts; this holds 500 ms of audio before sending to DCS/XLX.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Radio", systemImage: "radio") }

            DMRSettings()
                .tabItem { Label("Digital modes", systemImage: "antenna.radiowaves.left.and.right") }

            Form {
                Section {
                    Toggle("Send D-PRS positions to APRS-IS", isOn: $model.settings.aprsEnabled)
                    TextField("Server", text: $model.settings.aprsServer)
                    TextField("Port", value: $model.settings.aprsPort, format: .number.grouping(.never))
                } footer: {
                    Text("Positions the radio sends in its slow data while you transmit are forwarded at most once a minute.")
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("APRS", systemImage: "location") }
        }
        .frame(width: 520, height: 480)
    }
}

struct DMRSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                TextField("DMR ID", value: $model.settings.dmr.dmrId, format: .number.grouping(.never))
                SecureField("Hotspot password", text: $model.dmrPassword)
                TextField("Callsign", text: $model.settings.dmr.callsign)
                TextField("Talkgroup to listen to (0 = none)", value: $model.settings.dmr.talkgroup, format: .number.grouping(.never))
            } header: {
                Text("BrandMeister")
            } footer: {
                Text("ReflectorLink connects with BrandMeister's Open DMR Terminal Protocol as your plain DMR ID. The password is the hotspot security password set in BrandMeister SelfCare, not your account password; it is stored in your Keychain. Keying up on a talkgroup subscribes you to it.")
            }
            Section("Air interface") {
                Stepper("Colour code: \(model.settings.dmr.colorCode)", value: $model.settings.dmr.colorCode, in: 0...15)
                Text("Simplex (DMO) on timeslot 2, like an MMDVM simplex hotspot.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("P25, NXDN and M17") {
                TextField("P25 NAC (hex)", text: Binding(
                    get: { String(format: "%03X", model.settings.p25NAC) },
                    set: { if let v = UInt32($0, radix: 16), v <= 0xFFF { model.settings.p25NAC = v } }))
                TextField("NXDN ID", value: $model.settings.nxdnId, format: .number.grouping(.never))
                Stepper("NXDN RAN: \(model.settings.nxdnRAN)", value: $model.settings.nxdnRAN, in: 0...63)
                Stepper("M17 CAN: \(model.settings.m17CAN)", value: $model.settings.m17CAN, in: 0...15)
                Text("P25 uses your DMR ID. NAC 293, RAN 1 and CAN 0 are the MMDVMHost defaults; YSF and M17 need only your callsign.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Shown on BrandMeister") {
                TextField("Location", text: $model.settings.dmr.location)
                TextField("Description", text: $model.settings.dmr.description)
                TextField("Latitude", value: $model.settings.dmr.latitude, format: .number.precision(.fractionLength(4)))
                TextField("Longitude", value: $model.settings.dmr.longitude, format: .number.precision(.fractionLength(4)))
                TextField("Options (RPTO, optional)", text: $model.settings.dmr.options)
            }
        }
        .formStyle(.grouped)
    }
}
