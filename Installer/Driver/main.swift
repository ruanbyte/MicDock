import Darwin
import Foundation

// Only Apple Installer's startup-volume postinstall script calls this helper.
// There is no runtime override for the live destination or the backing store.
let arguments = CommandLine.arguments
guard getuid() == 0, geteuid() == 0, arguments.count == 3,
      let action = DriverTransaction.Operation(rawValue: arguments[1]), arguments[2] == "/" else {
    fputs("MicDock needs Apple Installer on the startup volume.\n", stderr)
    exit(EX_USAGE)
}

umask(0o022)
let transaction = DriverTransaction(library: URL(fileURLWithPath: "/Library"), owner: 0)
do {
    try transaction.perform(action, payload: action == .install ? DriverPayload.files : [:])
    print("MicDock audio component updated. Restart the Mac when convenient to reload audio devices.")
} catch {
    fputs("MicDock driver operation stopped: \(error)\n", stderr)
    exit(EX_SOFTWARE)
}
