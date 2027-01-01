import SwiftUI

/// What a protected change would do, before the finger. There is no way around the sensor here: without
/// one, or after a failure, the sheet names the terminal command and nothing else.
struct SettingsTouchSheet: View {
    @ObservedObject var store: SettingsStore

    var body: some View {
        if let asking = store.asking {
            VStack(alignment: .leading, spacing: SettingsLayout.sheetGap) {
                Text(verbatim: SettingsWords.touchTitle(asking.row.name)).font(.headline).accessibilityAddTraits(.isHeader)
                Text(verbatim: asking.row.id).font(SettingsLayout.realName).foregroundStyle(.secondary)
                facts(of: asking)
                if let list = asking.touch.list {
                    SettingsChangeList(text: list) { store.sawTheEnd(of: asking.id) }
                        .id(asking.id)
                        .frame(height: SettingsLayout.listHeight)
                }
                way(of: asking)
                buttons(of: asking)
            }
            .padding(SettingsLayout.sheetGap * 1.5)
            .frame(width: SettingsLayout.sheet)
        }
    }

    private func facts(of asking: SettingsStore.Asking) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: SettingsLayout.factGap, verticalSpacing: SettingsLayout.lineGap * 2) {
            if asking.touch.list == nil {
                line(SettingsWords.from, asking.touch.from)
                line(SettingsWords.to, asking.touch.to)
                line(SettingsWords.whom, asking.touch.forWhom)
                if let loosens = asking.touch.loosens, !loosens.isEmpty {
                    line(SettingsWords.loosens, loosens)
                } else if asking.row.isProtected {
                    line(SettingsWords.loosens, SettingsWords.loosensUnknown)
                }
            }
            if let code = asking.touch.code, asking.touch.hasSensor { line(SettingsWords.code, code) }
        }
    }

    private func line(_ label: String, _ text: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(verbatim: text.isEmpty ? SettingsWords.emptyValue : text.visible)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func way(of asking: SettingsStore.Asking) -> some View {
        if let failure = asking.failure {
            Label { Text(verbatim: failure.plain) } icon: { Image(systemName: "exclamationmark.triangle") }
            terminal(SettingsWords.touchFailed, asking)
        } else if let reason = asking.touch.unavailableReason {
            if !asking.touch.hasSensor && asking.touch.command != nil { terminal(reason, asking) }
            else { Text(reason) }
        } else if store.working != nil {
            HStack {
                ProgressView().controlSize(.small)
                Text(store.isSending ? SettingsWords.saving : SettingsWords.waitingForTouch)
            }
        } else if !asking.isRead {
            Text(SettingsWords.readToTheEnd)
        } else {
            Text(SettingsWords.oneTouch).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func terminal(_ text: String, _ asking: SettingsStore.Asking) -> some View {
        if let command = asking.touch.command {
            Text(text)
            SettingsCommand(command: command, name: asking.row.name.plain)
        }
    }

    private func buttons(of asking: SettingsStore.Asking) -> some View {
        HStack {
            Spacer()
            let isOver = asking.failure != nil || !asking.touch.canConfirm
            Button(isOver ? SettingsWords.close : SettingsWords.cancel) { store.cancelTouch() }
                .keyboardShortcut(.cancelAction)
                .disabled(store.isSending)
            if !isOver {
                Button(SettingsWords.useTouch, systemImage: "touchid") { store.useTouch() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(store.working != nil || !asking.isRead)
            }
        }
    }
}
