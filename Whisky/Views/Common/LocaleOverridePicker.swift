//
//  LocaleOverridePicker.swift
//  Whisky
//
//  This file is part of Whisky.
//
//  Whisky is free software: you can redistribute it and/or modify it under the terms
//  of the GNU General Public License as published by the Free Software Foundation,
//  either version 3 of the License, or (at your option) any later version.
//
//  Whisky is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
//  without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
//  See the GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License along with Whisky.
//  If not, see https://www.gnu.org/licenses/.
//

import SwiftUI
import WhiskyKit

/// A locale picker with the listed ``Locales`` and a Custom entry that takes
/// any locale identifier (#383).
///
/// Picking Custom puts the list choice on Auto and keeps the identifier in
/// its own field, so older versions read the setting as Auto. Both fields
/// change through one ``LocaleOverride`` assignment.
struct LocaleOverridePicker: View {
    let title: LocalizedStringKey
    @Binding var value: LocaleOverride

    private enum Choice: Hashable {
        case preset(Locales)
        case custom
    }

    var body: some View {
        Picker(title, selection: choice) {
            ForEach(Locales.allCases, id: \.self) { locale in
                Text(locale.pretty()).tag(Choice.preset(locale))
            }
            Divider()
            Text("locale.custom").tag(Choice.custom)
        }

        if let custom = value.custom {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent("locale.custom.field") {
                    // Monospaced for the identifier only; on the TextField itself
                    // the font would reach the Form's row label too.
                    TextField("locale.custom.field", text: customText, prompt: Text(verbatim: "en_IN.UTF-8"))
                        .labelsHidden()
                        .font(.system(.body, design: .monospaced))
                        .autocorrectionDisabled()
                }
                if let message = validationMessage(for: custom) {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // Each change sets both fields in one assignment, so the settings are
    // saved once and never with only one of them changed.
    private var choice: Binding<Choice> {
        Binding {
            value.custom != nil ? .custom : .preset(value.preset)
        } set: { newValue in
            switch newValue {
            case let .preset(locale):
                value = LocaleOverride(preset: locale, custom: nil)
            case .custom:
                guard value.custom == nil else { return }
                value = LocaleOverride(preset: .auto, custom: "")
            }
        }
    }

    private var customText: Binding<String> {
        Binding {
            value.custom ?? ""
        } set: { newValue in
            value.custom = newValue
        }
    }

    private func validationMessage(for identifier: String) -> LocalizedStringKey? {
        let name = CustomLocale.normalized(identifier)
        if name.isEmpty || !CustomLocale.isValid(name) {
            return "locale.custom.invalid"
        }
        if !CustomLocale.isInstalled(name) {
            return "locale.custom.notInstalled \(name)"
        }
        return nil
    }
}

#Preview {
    struct Harness: View {
        @State var listChoice = LocaleOverride(preset: .japanese, custom: nil)
        @State var valid = LocaleOverride(preset: .auto, custom: "en_IN.UTF-8")
        @State var malformed = LocaleOverride(preset: .auto, custom: "english")
        @State var missing = LocaleOverride(preset: .auto, custom: "xx_XX.UTF-8")

        var body: some View {
            Form {
                LocaleOverridePicker(title: "locale.title", value: $listChoice)
                LocaleOverridePicker(title: "locale.title", value: $valid)
                LocaleOverridePicker(title: "locale.title", value: $malformed)
                LocaleOverridePicker(title: "locale.title", value: $missing)
            }
            .formStyle(.grouped)
            .frame(width: 520)
        }
    }
    return Harness()
}
