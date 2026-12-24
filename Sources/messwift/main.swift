import Foundation
import MesswiftCore

let exitCode = CommandLineTool.run(arguments: Array(CommandLine.arguments.dropFirst()))
Foundation.exit(exitCode)
