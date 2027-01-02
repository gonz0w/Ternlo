const vscode = require("vscode");
const path = require("node:path");
const { LanguageClient } = require("vscode-languageclient/node");

let client;

exports.activate = async context => {
  if (!vscode.workspace.isTrusted) return;
  const cli = vscode.workspace.getConfiguration("ternlo").get("path") || process.env.TERNLO_PATH || "ternlo";
  if (cli !== "ternlo" && !path.isAbsolute(cli)) throw new Error("Use an absolute ternlo.path");
  context.subscriptions.push(vscode.debug.registerDebugAdapterDescriptorFactory("ternlo", {
    createDebugAdapterDescriptor(session) {
      const folder = session.workspaceFolder || vscode.workspace.workspaceFolders?.[0];
      if (!folder) throw new Error("Open a Ternlo project first");
      return new vscode.DebugAdapterExecutable(cli, ["debug", folder.uri.fsPath]);
    }
  }));
  const watcher = vscode.workspace.createFileSystemWatcher("**/*.{ternlo,sql,json,toml,lock,approved}");
  context.subscriptions.push(watcher);
  client = new LanguageClient("ternlo", "Ternlo", {command: cli, args: ["lsp"]}, {
    documentSelector: ["file", "ternlo-pkg"].map(scheme => ({scheme, language: "ternlo"})),
    synchronize: {fileEvents: watcher}
  });
  for (const command of ["check", "build", "test", "docs", "repl"]) {
    context.subscriptions.push(vscode.commands.registerCommand("ternlo." + command, async () => {
      const doc = vscode.window.activeTextEditor?.document;
      const folder = (doc && vscode.workspace.getWorkspaceFolder(doc.uri)) || vscode.workspace.workspaceFolders?.[0];
      if (!folder) return vscode.window.showErrorMessage("Open a Ternlo project folder first.");
      const cwd = folder.uri.fsPath;
      if (command === "repl") {
        vscode.window.createTerminal({name:"Ternlo", cwd, shellPath:cli, shellArgs:["repl", cwd]}).show();
        return;
      }
      const task = new vscode.Task({type:"ternlo", command}, folder, command, "Ternlo",
        new vscode.ProcessExecution(cli, [command, cwd], {cwd}));
      await vscode.tasks.executeTask(task);
    }));
  }
  await client.start();
  context.subscriptions.push(vscode.workspace.registerTextDocumentContentProvider("ternlo-pkg", {
    provideTextDocumentContent(uri) {
      return client.sendRequest("ternlo/packageSource", {uri: uri.toString()});
    }
  }));
};

exports.deactivate = () => client?.stop();
