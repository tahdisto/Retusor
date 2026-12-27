import Editor
import Edits
import SwiftUI

/// Which of a photo's edits to copy.
struct CopySheet: View {
    let state: AppState
    let request: AppState.CopyRequest
    @State private var groups = EditGroup.usual
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Copy Edits").font(.headline)
                Text("The chosen groups replace those of the other photo. A group with nothing changed resets it there.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            GroupPicker(groups: $groups, all: EditGroup.allCases, settings: request.settings)
            HStack {
                Button("All") { groups = Set(EditGroup.allCases) }
                Button("None") { groups = [] }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Copy") {
                    state.copyEdits(of: request.item, groups, isChosen: true)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).buttonStyle(.glassProminent).disabled(groups.isEmpty)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
        }
        .padding(20)
        .frame(width: 360)
    }
}

/// A box to check for each group, in two columns.
struct GroupPicker: View {
    @Binding var groups: Set<EditGroup>
    let all: [EditGroup]
    let settings: EditSettings

    var body: some View {
        let half = (all.count + 1) / 2
        HStack(alignment: .top, spacing: 16) {
            column(all.prefix(half))
            column(all.dropFirst(half))
        }
    }

    private func column(_ part: ArraySlice<EditGroup>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(part, id: \.self) { group in
                let isChanged = group.isChanged(in: settings)
                Toggle(isOn: Binding(get: { groups.contains(group) }, set: { if $0 { groups.insert(group) } else { groups.remove(group) } })) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(group.title)
                        if !isChanged { Text("Not changed").font(.caption).foregroundStyle(.secondary) }
                    }
                }
                .toggleStyle(.checkbox)
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .topLeading)
            }
        }
    }
}
