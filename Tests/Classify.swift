import Foundation
@main struct Classify {
    static func main() {
        let text = CommandLine.arguments.dropFirst().joined(separator: " ")
        let match = CueDetector(aliases: ["Adam", "Adam Lee"]).detect(text)
        print(match?.level == .question ? "question" : match == nil ? "none" : "mention")
    }
}
