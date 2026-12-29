const v = require("vscode");
const assert = require("node:assert/strict");

exports.run = async () => {
  const folder = v.workspace.workspaceFolders[0];
  const doc = await v.workspace.openTextDocument(v.Uri.joinPath(folder.uri, "src/app.ternlo"));
  await v.window.showTextDocument(doc);
  assert.equal(doc.languageId, "ternlo");
  await v.extensions.getExtension("ternlo-local.ternlo").activate();
  const exec = (name, ...args) => v.commands.executeCommand("vscode." + name, doc.uri, ...args);
  const pos = (key, n) => doc.positionAt(doc.getText().indexOf(key) + n);
  const p = pos("validate.reading", 11);
  assert.match((await exec("executeHoverProvider", p))[0].contents[0].value, /body:(?:&nbsp;| )Json/);
  assert.match((await exec("executeDefinitionProvider", pos("sql.find", 6)))[0].uri.path, /find.sql$/);
  assert.ok((await exec("executeReferenceProvider", p)).length >= 3);
  assert.ok((await exec("executeDocumentRenameProvider", p, "parse_reading")).size >= 3);
  assert.ok((await exec("executeCompletionItemProvider", pos("sql.find", 4))).items.some(x => x.label === "find"));
  assert.ok((await exec("executeDocumentSymbolProvider")).length >= 5);
  const editor = v.window.activeTextEditor;
  const original = doc.getText();
  await editor.edit(b => b.insert(pos("let rows = sql.history", 3), "  "));
  try {
    const edits = await exec("executeFormatDocumentProvider", {tabSize:4, insertSpaces:true});
    assert.ok(edits?.length);
    await editor.edit(b => edits.forEach(e => b.replace(e.range,e.newText)));
    assert.equal(doc.getText(), original);
  } finally {
    await v.commands.executeCommand("workbench.action.files.revert");
  }
  assert.ok((await exec("provideDocumentSemanticTokens")).data.length > 100);
  assert.ok(!doc.isDirty);
  console.log("Ternlo VS Code REST checks passed");
};
