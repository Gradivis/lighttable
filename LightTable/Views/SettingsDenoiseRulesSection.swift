//
//  SettingsDenoiseRulesSection.swift
//  LightTable
//
//  LL-d: the denoise rules table (DenoiseRules), edited in Settings. Each change saves on its own.
//

import SwiftUI

struct SettingsDenoiseRulesSection: View {
    @State private var rules = DenoiseRules.shared
    @State private var rows: [DenoiseRule] = []
    @State private var saveProblem: String?

    var body: some View {
        Section {
            if let problem = rules.problem ?? saveProblem {
                Text(problem).foregroundStyle(.secondary)
            }
            ForEach($rows) { $row in
                HStack(spacing: 8) {
                    TextField("Camera (any)", text: $row.camera).frame(minWidth: 160)
                    TextField("ISO from", value: $row.isoFrom, format: .number).frame(width: 70)
                    TextField("to (no limit)", value: $row.isoTo, format: .number).frame(width: 90)
                    Stepper(value: $row.amount, in: 0...100) { Text("\(row.amount)").monospacedDigit().frame(width: 30) }
                    Button { rows.removeAll { $0.id == row.id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).help("Remove this rule")
                }
                .labelsHidden()
            }
            HStack {
                Spacer()
                Button("Add Rule") { rows.append(DenoiseRule(camera: "", isoFrom: 3200, isoTo: nil, amount: 25)) }
            }
        } header: {
            Text(DenoiseRuleWords.section)
        } footer: {
            Text(DenoiseRuleWords.footer).foregroundStyle(.secondary)
        }
        .disabled(rules.problem != nil)
        .onAppear { rules.reload(); rows = rules.rules }
        .onChange(of: rows) { _, new in
            guard new != rules.rules else { return }
            do { try rules.save(new); saveProblem = nil } catch { saveProblem = "The rules could not be saved: \(error.localizedDescription)" }
        }
    }
}
