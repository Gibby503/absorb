import Foundation
import ImageIO
import Vision

var failures = [String]()
for path in CommandLine.arguments.dropFirst() {
    let imageURL = URL(fileURLWithPath: path)
    let orientations: [CGImagePropertyOrientation] = [.up, .left, .right, .down]
    let hasSignIn = try orientations.contains { orientation in
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        let handler = VNImageRequestHandler(url: imageURL, orientation: orientation, options: [:])
        try handler.perform([request])
        let text = (request.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
        let lower = text.lowercased()
        guard lower.contains("server address"), lower.contains("username") else { return false }
        print("\(path)\n\(text)")
        return true
    }
    if !hasSignIn {
        failures.append(path)
    }
}

if !failures.isEmpty {
    let message = "The Absorb sign-in form was not visible in \(failures.joined(separator: ", "))\n"
    FileHandle.standardError.write(Data(message.utf8))
    exit(1)
}
