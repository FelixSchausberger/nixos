import { execFile } from "node:child_process"

export type CommandResult = {
  exitCode: number
  stdout: string
}

export type CommandOptions = {
  // Extra environment for the child. The JS host's own environment is passed
  // along, so the child keeps PATH, HOME and the XDG roots.
  env?: Record<string, string>
}

export function runCommand(command: string, args: string[], options: CommandOptions = {}): Promise<CommandResult> {
  return new Promise((resolve) => {
    execFile(
      command,
      args,
      { encoding: "utf8", maxBuffer: 4 * 1024 * 1024, timeout: 5000, env: { ...process.env, ...options.env } },
      (error, stdout) => {
        resolve({
          exitCode: error ? (typeof error.code === "number" ? error.code : 1) : 0,
          stdout,
        })
      },
    )
  })
}
