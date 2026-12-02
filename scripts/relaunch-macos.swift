import AppKit
import Foundation
let destination=URL(fileURLWithPath:CommandLine.arguments[1]).standardizedFileURL
guard let identifier=Bundle(url:destination)?.bundleIdentifier else {fputs("Invalid app bundle\n",stderr);exit(1)}
let previous=NSWorkspace.shared.runningApplications.filter {$0.bundleIdentifier==identifier}
for app in previous { _ = app.terminate() }
let deadline=Date().addingTimeInterval(10)
while previous.contains(where:{!$0.isTerminated}) && Date()<deadline {
    RunLoop.current.run(until:Date().addingTimeInterval(0.1))
}
if previous.contains(where:{!$0.isTerminated}) {
    for app in previous where !app.isTerminated { _ = app.forceTerminate() }
    let forcedDeadline=Date().addingTimeInterval(5)
    while previous.contains(where:{!$0.isTerminated}) && Date()<forcedDeadline {
        RunLoop.current.run(until:Date().addingTimeInterval(0.1))
    }
}
guard previous.allSatisfy({$0.isTerminated}) else {fputs("Old PocketSSH did not exit; new instance was not launched.\n",stderr);exit(1)}
let configuration=NSWorkspace.OpenConfiguration()
configuration.activates=true
configuration.createsNewApplicationInstance=true
NSWorkspace.shared.openApplication(at:destination,configuration:configuration) { application,error in
    guard error==nil,application != nil else {fputs("Failed to open new PocketSSH\n",stderr);exit(1)}
    print("Restarted PocketSSH from the new build.");exit(0)
}
Timer.scheduledTimer(withTimeInterval:15,repeats:false){_ in fputs("Timed out opening new PocketSSH\n",stderr);exit(1)}
RunLoop.main.run()
