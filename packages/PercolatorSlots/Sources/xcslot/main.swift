import Foundation
import Slots

// `xcslot`: machine-wide build/test slot queue (spec §1 CLI). Parsing and messages are pure, in `Slots` (`RunPlan`).
let dispositions = SignalDispositions.capture()  // before anything changes a disposition
let environment = ProcessInfo.processInfo.environment
let command: CLICommand
do {
    command = try CLIParse.parse(Array(CommandLine.arguments.dropFirst()), environment: environment)
} catch {
    Console.error("xcslot: \(error.message)")
    Console.error(CLIParse.usage)
    exit(ExitCode.usage)
}

switch command {
case .run(let options): exit(await RunCommand(options: options, environment: environment, dispositions: dispositions).execute())
case .status(let json, let pool, let api, let devices):
    exit(StatusCommand.run(json: json, pool: pool, api: api, devices: devices, environment: environment))
case .watch(let pool, let api, let devices): exit(WatchCommand.run(pool: pool, api: api, devices: devices, environment: environment))
case .api(let json): exit(APIVersion.list(json: json))
case .history(let json, let pool): exit(HistoryCommand.run(json: json, pool: pool, environment: environment))
case .prioritize(let worktree, let duration, let clear, let exclude, let json, let api):
    exit(PrioritizeCommand.run(
        worktree: worktree, duration: duration, clear: clear, exclude: exclude, json: json, api: api, environment: environment))
case .cancel(let pool, let seq, let api): exit(CancelCommand.run(pool: pool, seq: seq, api: api, environment: environment))
case .budget(let pool, let budget, let api): exit(BudgetCommand.run(pool: pool, budget: budget, api: api, environment: environment))
case .cores(let setting, let api): exit(CoresCommand.run(setting, api: api, environment: environment))
case .follow(let pool, let seq, let api, let after):
    exit(await FollowCommand.follow(pool: pool, seq: seq, api: api, after: after, environment: environment))
case .timelines(let api): exit(FollowCommand.timelines(api: api, environment: environment))
case .simRegister(let udid, let worktree): exit(SimCommand.register(udid: udid, worktree: worktree, environment: environment))
case .simList(let json, let query, let api): exit(SimCommand.list(json: json, query: query, api: api, environment: environment))
case .simPrune: exit(SimCommand.prune(environment: environment))
case .simEnsure(let name, let type, let runtime, let worktree):
    exit(SimCommand.ensure(name: name, type: type, runtime: runtime, worktree: worktree, environment: environment))
case .xcodeList(let json, let api): exit(XcodeCommand.list(json: json, api: api, environment: environment))
case .simEnsureJSON(let request, let api): exit(SimCommand.ensureJSON(request, api: api, environment: environment))
case .simDelete(let target, let api): exit(SimCommand.delete(target, api: api, environment: environment))
case .simExpire(let request, let api): exit(SimCommand.expire(request, api: api, environment: environment))
case .simImport(let from, let inside, let api): exit(SimCommand.importing(from: from, inside: inside, api: api, environment: environment))
case .simServices(let request, let api): exit(SimCommand.services(request, api: api, environment: environment))
case .simCheckoutServices(let request, let api): exit(SimCommand.checkoutServices(request, api: api, environment: environment))
case .derivedDataDelete(let target, let api): exit(DerivedDataCommand.delete(target, api: api, environment: environment))
case .shim(let tool, let arguments):
    exit(await ShimCommand(tool: tool, arguments: arguments, environment: environment, dispositions: dispositions).execute())
case .shimSupports: exit(ExitCode.ok)
case .shimsInstall(let directory, let json, let api):
    exit(ShimsCommand.install(directory: directory, json: json, api: api, environment: environment))
case .shimsUninstall(let directory, let json, let api):
    exit(ShimsCommand.uninstall(directory: directory, json: json, api: api, environment: environment))
case .shimsStatus(let directory, let json, let api):
    exit(ShimsCommand.status(directory: directory, json: json, api: api, environment: environment))
case .shimsPath: exit(ShimsCommand.path(environment: environment))
case .coldState(let command): exit(ColdStateCommand.run(command: command, environment: environment))
case .vmTest(let arguments): exit(VMTestCommand(arguments: arguments, environment: environment, dispositions: dispositions).execute())
case .vmStage(let arguments): exit(VMStage.execute(arguments, environment: environment, dispositions: dispositions))
case .vmBuild(let arguments): exit(VMBuild.execute(arguments, environment: environment, dispositions: dispositions))
case .vmBoot(let arguments): exit(VMBoot.execute(arguments, environment: environment, dispositions: dispositions))
case .vmImage(.stage(let arguments)):
    exit(VMImageStage.execute(arguments, environment: environment, dispositions: dispositions))
case .vmImage(let command): exit(VMImageCommand(environment: environment, dispositions: dispositions).execute(command))
case .version:
    Console.out(CLIParse.version)
    exit(ExitCode.ok)
}
