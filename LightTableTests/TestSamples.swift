//
//  TestSamples.swift
//  LightTableTests
//
//  Where the tests that need real photos or models look for them: the folder LT_SAMPLES names, else ~/LightTable-samples.
//  None are in the repository, and a test whose sample is not there is skipped.
//

import Foundation

enum TestSamples {
    static let folder = ProcessInfo.processInfo.environment["LT_SAMPLES"] ?? NSHomeDirectory() + "/LightTable-samples"
}
