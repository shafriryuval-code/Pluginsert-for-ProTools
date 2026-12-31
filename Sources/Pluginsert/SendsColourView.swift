import SwiftUI

extension AppState {
    func setSendColour(_ colour: RGB) {
        guard colour != config.sendColour || config.sendsColour == nil else { return }
        var updated = config   // changed in one go, so it's saved once
        updated.setSendColour(colour)
        config = updated
    }
}

/// The SENDS tab: a filled box in its own colour, so it doesn't look like a type button.
struct SendsTabLabel: View {
    let name: String
    let selected: Bool
    let colour: RGB

    var body: some View {
        let ink = selected ? (colour.isLight ? Color.black.opacity(0.85) : .white) : Look.text
        HStack(spacing: 7) {
            Image(systemName: "arrowshape.turn.up.right.fill").font(.system(size: 12, weight: .bold))
            Text(name).font(.system(size: 14, weight: .heavy, design: .rounded))
        }
        .foregroundStyle(ink)
        .fixedSize()
        .padding(.horizontal, 16)
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 9).fill(colour.color.opacity(selected ? 1 : 0.28)))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(colour.edge.color, lineWidth: 1.5))
        .contentShape(Rectangle())
    }
}

/// Pro Tools' Color Palette, and a colour of your own.
struct SendsColourPicker: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Sends colour").font(.system(size: 13, weight: .bold, design: .rounded))
                Spacer()
                Button("Default") { state.setSendColour(AppConfig.standardSendColour) }
                    .help("Back to violet")
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(22), spacing: 3), count: AppConfig.sendsColumns), spacing: 3) {
                ForEach(AppConfig.sendsColours, id: \.self) { colour in
                    let on = state.config.sendColour == colour
                    Button { state.setSendColour(colour) } label: {
                        RoundedRectangle(cornerRadius: 3).fill(colour.color).frame(width: 22, height: 22)
                            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(on ? Color.white : Color.black.opacity(0.5), lineWidth: on ? 2 : 1))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(colour.hex)
                    .accessibilityLabel("Colour " + colour.hex)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            ColorPicker("Other colour", selection: Binding(get: { state.config.sendColour.color }, set: { state.setSendColour(RGB($0)) }), supportsOpacity: false)
                .font(.system(size: 12, design: .rounded))
        }
        .padding(14)
        .fixedSize()
    }
}
