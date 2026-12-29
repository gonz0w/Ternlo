"""Build a local VSIX from the locked production dependencies."""
from pathlib import Path
import json
import zipfile

root = Path(__file__).resolve().parent
out = root.parents[1] / "compiler/_build/m10/ternlo.vsix"
out.parent.mkdir(parents=True, exist_ok=True)
pkg = json.loads((root / "package.json").read_text())
manifest = f"""<PackageManifest Version="2.0.0" xmlns="http://schemas.microsoft.com/developer/vsx-schema/2011">
<Metadata>
<Identity Language="en-US" Id="{pkg['name']}" Version="{pkg['version']}" Publisher="{pkg['publisher']}"/>
<DisplayName>{pkg['displayName']}</DisplayName><Description>{pkg['description']}</Description>
<Properties><Property Id="Microsoft.VisualStudio.Code.Engine" Value="{pkg['engines']['vscode']}"/></Properties>
</Metadata>
<Installation><InstallationTarget Id="Microsoft.VisualStudio.Code"/></Installation>
<Dependencies/>
<Assets><Asset Type="Microsoft.VisualStudio.Code.Manifest" Path="extension/package.json" Addressable="true"/></Assets>
</PackageManifest>"""
files = [root / name for name in ("package.json", "README.md", "extension.js",
                                  "language-configuration.json", "ternlo.tmLanguage.json")]
for dep in json.loads((root / "package-lock.json").read_text())["packages"]:
    if dep:
        folder = root / dep
        if not (folder / "package.json").is_file():
            raise SystemExit("Run npm ci --ignore-scripts first")
        files.extend(p for p in folder.rglob("*") if p.is_file() and not p.is_symlink())
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as archive:
    archive.writestr("extension.vsixmanifest", manifest)
    types = {"vsixmanifest": "text/xml", "json": "application/json", "js": "application/javascript"}
    for file in sorted(set(files)):
        if file.suffix:
            types.setdefault(file.suffix[1:], "application/octet-stream")
        archive.write(file, "extension/" + file.relative_to(root).as_posix())
    archive.writestr("[Content_Types].xml",
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">' +
        "".join(f'<Default Extension="{ext}" ContentType="{mime}"/>' for ext, mime in types.items()) + '</Types>')
print(out)
