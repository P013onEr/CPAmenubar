import AppKit
import Foundation

let appPath = CommandLine.arguments[1]
let iconPath = CommandLine.arguments[2]

guard let image = NSImage(contentsOfFile: iconPath) else {
    fputs("Failed to load icon image\n", stderr)
    exit(1)
}

let ok = NSWorkspace.shared.setIcon(image, forFile: appPath, options: [])
if !ok {
    fputs("Failed to set bundle icon\n", stderr)
    exit(1)
}
