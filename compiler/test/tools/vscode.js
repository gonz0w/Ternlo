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
  const registry = folder.name === "consumer";
  if (folder.name === "rest-packages" || registry) {
    const hover = (await exec("executeHoverProvider", p))[0].contents[0].value;
    assert.match(hover, /web\.validation\.reading/);
    const [target] = await exec("executeDefinitionProvider", p);
    if (registry) assert.equal(target.uri.scheme, "ternlo-pkg");
    else assert.match(target.uri.path, /packages\/sensor_validation\/src\/validation.ternlo$/);
    const dep = await v.workspace.openTextDocument(target.uri);
    await v.window.showTextDocument(dep);
    assert.equal(dep.getText(target.range), "reading");
    const refs = await v.commands.executeCommand("vscode.executeReferenceProvider", dep.uri, target.range.start);
    const back = refs.find(r => r.uri.toString() === doc.uri.toString() && r.range.contains(p));
    assert.ok(back);
    await v.window.showTextDocument(doc, {selection: back.range});
    const refused = await exec("executeDocumentRenameProvider", p, registry ? "parse_reading" : "field").catch(error => {
      assert.match(error.message, registry ? /rename|checked project/i : /already bound/);
    });
    assert.ok(!refused?.size);
    console.log("Ternlo package navigation and rename refusal passed");
  }
  assert.match((await exec("executeDefinitionProvider", pos("sql.find", 6)))[0].uri.path, /find.sql$/);
  assert.ok((await exec("executeReferenceProvider", p)).length >= 3);
  if (!registry) assert.ok((await exec("executeDocumentRenameProvider", p, "parse_reading")).size >= 3);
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
