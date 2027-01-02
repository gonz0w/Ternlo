# Ternlo for VS Code

Install the VSIX locally with Extensions → Install from VSIX. Set the user setting **ternlo.path** to the absolute path of **compiler/bin/ternlo**, then reload the window. The compiler needs Mix, Elixir 1.20 and OTP 29 on PATH. You can also use TERNLO_PATH or put the compiler's bin directory on PATH. Only trusted workspaces are supported.

Open the project folder containing src, then open a .ternlo file. Try hover, definition, references, completion, rename, quick fixes, outline and Format Document. Use the command palette to check, build, test, generate docs or start a REPL. Tasks use files on disk.

[Navigate approved packages](../../compiler/TOOLS.md#navigate-approved-packages) to compare hover with the CLI, jump back to callers, and recover after a lock change. Registry documents open read-only.

To rebuild, run npm ci --ignore-scripts followed by python3 package.py from this directory. The package includes the pinned language client and its dependencies. The Ternlo checkout is separate.

## Debug Ternlo tests

Open the project root in a trusted workspace and select **Debug Ternlo tests** in Run and Debug. Set a breakpoint on a function declaration before starting the session. Use Step Over to advance through the selected function’s outer statements. Inspect numeric and Boolean arguments and simple local bindings under Scalar arguments and locals. Continue resumes to the next breakpoint. The adapter runs local tests in a fresh Erlang VM. It has no live service attachment or expression evaluator. The compiler must support the debug subcommand.
