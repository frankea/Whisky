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
/// its own field, so older versions read the setting as Auto.
struct LocaleOverridePicker: View {
    let title: LocalizedStringKey
    @Binding var preset: Locales
    @Binding var custom: String?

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

        if let custom {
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

    private var choice: Binding<Choice> {
        Binding {
            custom != nil ? .custom : .preset(preset)
        } set: { newValue in
            switch newValue {
            case let .preset(locale):
                custom = nil
                preset = locale
            case .custom:
                guard custom == nil else { return }
                custom = ""
                preset = .auto
            }
        }
    }

    private var customText: Binding<String> {
        Binding {
            custom ?? ""
        } set: { newValue in
            custom = newValue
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
        @State var listChoice = Locales.japanese
        @State var noCustom: String?
        @State var validChoice = Locales.auto
        @State var valid: String? = "en_IN.UTF-8"
        @State var malformedChoice = Locales.auto
        @State var malformed: String? = "english"
        @State var missingChoice = Locales.auto
        @State var missing: String? = "xx_XX.UTF-8"

        var body: some View {
            Form {
                LocaleOverridePicker(title: "locale.title", preset: $listChoice, custom: $noCustom)
                LocaleOverridePicker(title: "locale.title", preset: $validChoice, custom: $valid)
                LocaleOverridePicker(title: "locale.title", preset: $malformedChoice, custom: $malformed)
                LocaleOverridePicker(title: "locale.title", preset: $missingChoice, custom: $missing)
            }
            .formStyle(.grouped)
            .frame(width: 520)
        }
    }
    return Harness()
}
