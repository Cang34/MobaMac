import Darwin
import MobaMacCore

// Fast-path: When OpenSSH invokes MobaMac as `SSH_ASKPASS` helper (`--askpass-helper <prompt>`),
// complete the Unix domain socket handshake and exit immediately without initializing AppKit/SwiftUI.
if CommandLine.arguments.contains("--askpass-helper") {
    let code = SSHAskPassClient.runFromProcessArgs(CommandLine.arguments)
    Darwin.exit(code)
}

MobaMacApp.main()
