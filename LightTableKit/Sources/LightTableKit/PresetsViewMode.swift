//
//  PresetsViewMode.swift
//  LightTableKit
//
//  PV1 (2026-11-30): how the Presets box shows its presets. Visual draws a small picture of the photo with each preset on
//  it; List shows the names only and draws no pictures. Both group the presets by family. The raw strings are what
//  preferences.json keeps, so they never change.
//

public enum PresetsViewMode: String, Codable, CaseIterable, Sendable {
    case visual
    case list
}
