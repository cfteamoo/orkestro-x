// The network helper: SSH, SFTP and FTP for one tab, in a process of its own.
// Started by the app, which talks to it over its input and output (OrkestroCore/Net).
import Foundation
import OrkestroCore
import OrkestroNet

// The build's check of the sandbox:
// --boxtest ssh|ftp <hidden file> <file that must not get written> <file in the home folder>
let arguments = CommandLine.arguments
if arguments.count == 6, arguments[1] == "--boxtest", let kind = NetStart.Kind(rawValue: arguments[2]) {
    exit(NetSandbox.selfTest(kind: kind, hiddenFile: arguments[3], outsideFile: arguments[4], homeFile: arguments[5]) == 0 ? 0 : 1)
}

NetHelperServer().run()
