import Foundation
import Vision

var failures = [String]()
for path in CommandLine.arguments.dropFirst() {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["en-US"]
    let imageURL = URL(fileURLWithPath: path)
    let handler = VNImageRequestHandler(url: imageURL, options: [:])
    try handler.perform([request])
    let text = (request.results ?? [])
        .compactMap { $0.topCandidates(1).first?.string }
        .joined(separator: "\n")
    print("\(path)\n\(text)")
    let lower = text.lowercased()
    if !lower.contains("absorb")
        || !(lower.contains("server address") || lower.contains("username")) {
        failures.append(path)
    }
}

if !failures.isEmpty {
    let message = "The Absorb sign-in form was not visible in \(failures.joined(separator: ", "))\n"
    FileHandle.standardError.write(Data(message.utf8))
    exit(1)
}
