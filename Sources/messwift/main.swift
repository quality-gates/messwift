import Foundation
import MesswiftCore

let output = Data("messwift \(MesswiftVersion.current)\n".utf8)
FileHandle.standardOutput.write(output)
Foundation.exit(0)
