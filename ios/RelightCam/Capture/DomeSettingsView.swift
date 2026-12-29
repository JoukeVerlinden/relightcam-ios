import SwiftUI
import CoreMIDI
import UniformTypeIdentifiers

/// Settings for capturing with a MIDI light dome (see DomeMIDI).
struct DomeSettingsView: View {
    @Bindable var dome: DomeMIDI
    @Environment(\.dismiss) private var dismiss
    @State private var importingLights = false
    @State private var lightsError: String?

    /// light time steps: 10 ms up to 100 ms, then 50 ms up to 2 s
    static let lightSteps = Array(stride(from: 0, through: 100, by: 10)) + Array(stride(from: 150, through: 2000, by: 50))

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if dome.outputs.isEmpty {
                        Label("No light dome connected", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(Look.dim)
                    }
                    if let name = dome.outputs.first?.name, dome.outputs.count == 1, dome.selectedOutput == nil {
                        Label(name, systemImage: "checkmark").foregroundStyle(Look.good)
                    }
                    // only needed with more than one dome-like device (or a choice made earlier)
                    if dome.outputs.count > 1 || dome.selectedOutput != nil {
                        Picker("Send to", selection: $dome.selectedOutput) {
                            Text("All devices").tag(MIDIUniqueID?.none)
                            ForEach(dome.outputs) { Text($0.name).tag(MIDIUniqueID?.some($0.id)) }
                        }
                    }
                } header: {
                    Text("Dome controller").formHeading()
                } footer: {
                    Text("Connect the dome's Arduino to the iPhone with a USB cable (USB-C, or Lightning with Apple's USB 3 Camera Adapter). It appears here by itself.").font(.inter(.caption)).foregroundStyle(Look.dim)
                }

                Section {
                    if let l = dome.lights {
                        HStack(spacing: 14) {
                            LightPlan(directions: l.directions, highlight: dome.previewOn ? dome.previewLED : nil).frame(width: 130, height: 130)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(l.name).font(.inter(.subheadline, .semibold)).lineLimit(3)
                                Text("\(l.count) LEDs\(dome.lightsAreCustom ? "" : " (default)")").font(.inter(.caption)).foregroundStyle(Look.dim)
                            }
                        }
                        Toggle("Give photos these directions", isOn: $dome.useLights)
                        if dome.ledCount != l.count {
                            Button {
                                dome.ledCount = min(l.count, DomeMIDI.maxLEDs)
                            } label: {
                                Label("The file has \(l.count) LEDs, the dome is set to \(dome.ledCount). Use \(l.count)", systemImage: "exclamationmark.triangle")
                            }
                        }
                    } else {
                        Text("No light positions").foregroundStyle(Look.dim)
                    }
                    Button { importingLights = true } label: { Label("Import an .lp file", systemImage: "doc.badge.plus") }
                    if dome.lightsAreCustom {
                        Button { dome.useDefaultLights() } label: {
                            Label("Use the default (\(DomeMIDI.defaultLightsName))", systemImage: "arrow.uturn.backward")
                        }
                    }
                } header: {
                    Text("Light positions").formHeading()
                } footer: {
                    Text("A relight .lp file: line 1 of the list is LED 1, line 2 is LED 2, and so on. With it, each dome photo gets its LED's light direction, so the sphere isn't needed. The x and y axes must match how the phone sits on the dome (x to the right of the photo, y to its top).").font(.inter(.caption)).foregroundStyle(Look.dim)
                }

                Section {
                    Stepper("LEDs: \(dome.ledCount)", value: $dome.ledCount, in: 1...DomeMIDI.maxLEDs)
                    VStack(alignment: .leading) {
                        Text("Brightness: \(Int((Double(dome.velocity) / 127 * 100).rounded())) %")
                        Slider(value: Binding(get: { Double(dome.velocity) }, set: { dome.velocity = Int($0) }), in: 1...127)
                    }
                    Stepper {
                        Text("Light before each photo: \(dome.settleMS) ms")
                    } onIncrement: {
                        if let v = Self.lightSteps.first(where: { $0 > dome.settleMS }) { dome.settleMS = v }
                    } onDecrement: {
                        if let v = Self.lightSteps.last(where: { $0 < dome.settleMS }) { dome.settleMS = v }
                    }
                } header: {
                    Text("LEDs").formHeading()
                } footer: {
                    Text("Each LED is lit this long before its photo, then the app saves the first camera frame exposed entirely under it and turns the LED off. Longer is steadier; shorter is faster.").font(.inter(.caption)).foregroundStyle(Look.dim)
                }

                Section {
                    Toggle("Light an LED while framing", isOn: $dome.previewOn)
                    Stepper("Framing LED: \(dome.previewLED + 1)", value: $dome.previewLED, in: 0...max(0, dome.ledCount - 1))
                        .disabled(!dome.previewOn)
                } footer: {
                    Text("Set focus and exposure with this LED on, then tap Lock.").font(.inter(.caption)).foregroundStyle(Look.dim)
                }
            }
            .font(.inter(.subheadline))
            .scrollContentBackground(.hidden)
            .background(Look.page)
            .navigationTitle("Light dome")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onAppear { dome.refresh() }
            .onChange(of: dome.previewOn) { dome.showPreview() }
            .onChange(of: dome.previewLED) { dome.showPreview() }
            .onChange(of: dome.velocity) { dome.showPreview() }
            .onChange(of: dome.ledCount) {
                if dome.previewLED >= dome.ledCount { dome.previewLED = dome.ledCount - 1 }
            }
            .fileImporter(isPresented: $importingLights, allowedContentTypes: [.item]) { result in
                switch result {
                case .success(let url):
                    do { try dome.importLights(from: url) } catch { lightsError = error.localizedDescription }
                case .failure(let e):
                    lightsError = e.localizedDescription
                }
            }
            .alert("Can't use this file", isPresented: Binding(get: { lightsError != nil }, set: { if !$0 { lightsError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(lightsError ?? "") }
        }
        .preferredColorScheme(.dark) // it opens over the camera, in a dark room
    }
}
