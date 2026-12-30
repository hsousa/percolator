import Foundation
import JavaScriptCore

/// Runs a JavaScript panel (ADR 0053) on JavaScriptCore: the script defines `render(input)`, which gets the panel's stdin
/// (`{event, state, props, context}`, `{}` parts when missing or not JSON) and returns the view tree, printed as one line
/// of JSON. The host API is `percolator.run`, `percolator.runAll`, `percolator.cache.read`/`write` and `console`
/// (to stderr); nothing else reaches outside the context (no timers, network or files). `render` may be `async`, but
/// every host call is synchronous, so its promise settles before the runner prints.
public enum PanelScript {
    public struct Outcome: Sendable, Equatable {
        public var output: Data
        public var error: Data
        public var status: Int32
    }

    /// Exit status of a script that threw, printed nothing or returned something that isn't JSON.
    public static let failureStatus: Int32 = 1
    /// Cache file names: a plain name in the panel's cache folder, never a path.
    static let maxCacheName = 64

    /// - Parameters:
    ///   - name: the script's path, for error messages and stacks.
    ///   - cache: the panel's cache folder (`PERCOLATOR_PANEL_CACHE`); nil = reads are null and writes are dropped.
    public static func run(source: String, name: String, stdin: Data, cache: URL?, commands: any ScriptCommands) -> Outcome {
        let log = Log()
        guard let context = JSContext() else { return log.failure("JavaScriptCore couldn't start.") }
        var thrown: JSValue?
        context.exceptionHandler = { _, exception in thrown = exception }
        install(in: context, log: log, cache: cache, commands: commands)
        context.evaluateScript(prelude)
        context.evaluateScript(source, withSourceURL: URL(fileURLWithPath: name))
        if let exception = thrown { return log.failure(describe(exception)) }

        // Through the global scope, so a `const render = …` counts too (it isn't a property of the global object).
        guard let render = context.evaluateScript("typeof render === 'function' ? render : undefined"), !render.isUndefined else {
            return log.failure("\(name) doesn't define a render(input) function.")
        }
        let input = context.evaluateScript(readInput)?.call(withArguments: [String(decoding: stdin, as: UTF8.self)])
        var result = render.call(withArguments: [input ?? JSValue(newObjectIn: context) as Any])
        if let exception = thrown { return log.failure(describe(exception)) }
        if let promise = result, isThenable(promise, in: context) {
            let settled = Settled()
            let fulfilled: @convention(block) (JSValue) -> Void = { settled.value = $0 }
            let rejected: @convention(block) (JSValue) -> Void = { settled.error = $0 }
            // The handlers run as the call returns (JavaScriptCore drains its microtasks then).
            promise.invokeMethod("then", withArguments: [unsafeBitCast(fulfilled, to: AnyObject.self), unsafeBitCast(rejected, to: AnyObject.self)])
            if let exception = thrown { return log.failure(describe(exception)) }
            if let error = settled.error { return log.failure(describe(error)) }
            guard let value = settled.value else {
                return log.failure("render's promise didn't settle: it may only await percolator's own calls, which return at once.")
            }
            result = value
        }
        let json = context.objectForKeyedSubscript("JSON")?.invokeMethod("stringify", withArguments: [result as Any])
        if let exception = thrown { return log.failure(describe(exception)) }
        guard let json, json.isString, let text = json.toString(), text.hasPrefix("{") else {
            return log.failure("render(input) must return the view tree, an object.")
        }
        return Outcome(output: Data((text + "\n").utf8), error: log.data, status: 0)
    }

    // MARK: - Host API

    /// Native functions under one hidden global the prelude wraps, checks and removes.
    private static func install(in context: JSContext, log: Log, cache: URL?, commands: any ScriptCommands) {
        let native = JSValue(newObjectIn: context)
        let write: @convention(block) (String) -> Void = { log.append($0) }
        let runAll: @convention(block) (JSValue) -> JSValue = { list in
            let requests = (list.toArray() ?? []).compactMap { entry -> ScriptCommand? in
                guard let entry = entry as? [String: Any], let arguments = entry["argv"] as? [String] else { return nil }
                return ScriptCommand(
                    arguments: arguments, stdin: (entry["stdin"] as? String).map { Data($0.utf8) }, timeout: entry["timeout"] as? Double)
            }
            let results = commands.run(requests).map { result -> [String: Any] in
                ["status": Int(result.status), "stdout": String(decoding: result.stdout, as: UTF8.self),
                 "stderr": String(decoding: result.stderr, as: UTF8.self)]
            }
            return JSValue(object: results, in: JSContext.current())
        }
        let read: @convention(block) (String) -> JSValue = { name in
            guard let file = file(name, in: cache), let data = try? Data(contentsOf: file) else { return JSValue(nullIn: JSContext.current()) }
            return JSValue(object: String(decoding: data, as: UTF8.self), in: JSContext.current())
        }
        let store: @convention(block) (String, String) -> Bool = { name, text in
            guard let cache, let file = file(name, in: cache) else { return false }
            try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            return (try? Data(text.utf8).write(to: file, options: .atomic)) != nil
        }
        native?.setObject(write, forKeyedSubscript: "log" as NSString)
        native?.setObject(runAll, forKeyedSubscript: "runAll" as NSString)
        native?.setObject(read, forKeyedSubscript: "read" as NSString)
        native?.setObject(store, forKeyedSubscript: "write" as NSString)
        context.setObject(native, forKeyedSubscript: "__percolatorNative" as NSString)
    }

    /// A file in the cache folder: a plain name of letters, digits, `.`, `_`, `-`, not starting with `.`.
    static func file(_ name: String, in cache: URL?) -> URL? {
        guard let cache, !name.isEmpty, name.count <= maxCacheName, !name.hasPrefix("."),
              name.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0)) })
        else { return nil }
        return cache.appending(path: name, directoryHint: .notDirectory)
    }

    /// The JavaScript side of the host API: argument checks with readable errors, frozen objects.
    private static let prelude = """
    (function (native) {
      "use strict";
      const format = (args) => args.map((a) => {
        if (typeof a === "string") return a;
        if (a instanceof Error) return a.stack ? `${a}\\n${a.stack}` : String(a);
        try { const text = JSON.stringify(a); return text === undefined ? String(a) : text; } catch { return String(a); }
      }).join(" ");
      const command = (argv, options) => {
        if (!Array.isArray(argv) || argv.length === 0 || !argv.every((a) => typeof a === "string")) {
          throw new TypeError("a command is a non-empty array of strings, like [\\"gh\\", \\"issue\\", \\"list\\"]");
        }
        const stdin = options && options.stdin;
        if (stdin !== undefined && typeof stdin !== "string") throw new TypeError("stdin must be a string");
        const timeout = options && options.timeout;
        if (timeout !== undefined && !(typeof timeout === "number" && timeout > 0 && timeout <= 86400)) {
          throw new TypeError("timeout must be a number of seconds");
        }
        return { argv, ...(stdin === undefined ? {} : { stdin }), ...(timeout === undefined ? {} : { timeout }) };
      };
      const log = (...args) => native.log(format(args));
      globalThis.console = Object.freeze({ log, info: log, warn: log, error: log, debug: log });
      globalThis.percolator = Object.freeze({
        run: (argv, options) => native.runAll([command(argv, options)])[0],
        runAll: (commands) => {
          if (!Array.isArray(commands)) throw new TypeError("runAll takes an array of commands");
          return commands.length === 0 ? [] : native.runAll(commands.map((c) => (Array.isArray(c) || !c ? command(c) : command(c.argv, c))));
        },
        cache: Object.freeze({
          read: (name) => native.read(String(name)),
          write: (name, text) => native.write(String(name), String(text)),
        }),
      });
    })(globalThis.__percolatorNative);
    delete globalThis.__percolatorNative;
    """

    private static let readInput = """
    (function (text) {
      let value;
      try { value = JSON.parse(text); } catch { value = {}; }
      const root = value && typeof value === "object" && !Array.isArray(value) ? value : {};
      const part = (v) => v && typeof v === "object" && !Array.isArray(v) ? v : {};
      return { event: part(root.event), state: part(root.state), props: part(root.props), context: part(root.context) };
    })
    """

    // MARK: - Helpers

    private static func isThenable(_ value: JSValue, in context: JSContext) -> Bool {
        context.evaluateScript("(v) => v !== null && typeof v === 'object' && typeof v.then === 'function'")?
            .call(withArguments: [value]).toBool() == true
    }

    /// `Error: message (file:line)` and the stack, as stderr shows it.
    static func describe(_ exception: JSValue) -> String {
        var text = exception.toString() ?? "An exception"
        if let line = exception.objectForKeyedSubscript("line"), line.isNumber {
            let file = exception.objectForKeyedSubscript("sourceURL")?.toString().map { URL(fileURLWithPath: $0).lastPathComponent }
            text += " (\(file.map { "\($0):" } ?? "line ")\(line.toInt32()))"
        }
        if let stack = exception.objectForKeyedSubscript("stack"), stack.isString, let trace = stack.toString(), !trace.isEmpty {
            text += "\n" + trace
        }
        return text
    }

    /// Standard error: `console` lines, then the failure.
    private final class Log {
        var data = Data()

        func append(_ line: String) {
            data.append(Data((line + "\n").utf8))
        }

        func failure(_ message: String) -> Outcome {
            append(message)
            return Outcome(output: Data(), error: data, status: PanelScript.failureStatus)
        }
    }

    private final class Settled {
        var value: JSValue?
        var error: JSValue?
    }
}
