# Fixing "does not exist" errors in OpenSAFELY: Debug ehrQL dataset (Windows)

## Symptom

Running the VS Code command **OpenSAFELY: Debug ehrQL dataset** (Ctrl+Shift+P) opens
the output panel, but fails with something like:

```
usage: ehrql debug [-h] [--no-subprocess] [--dummy-tables DUMMY_TABLES_PATH]
                   [--display-format {ascii,html}]
                   dataset_definition
ehrql debug: error: argument dataset_definition: c:\Users\...\CancerRefs\analysis\dataset_definition.py does not exist
```

Note that the error shows the **full absolute Windows path** to the file,
instead of a short path relative to the project folder (e.g.
`analysis/dataset_definition.py`).

## Root cause

This is a bug in the `bennettoxford.opensafely` VS Code extension itself (not
in this project, and not in `ehrql`). It only shows up on native Windows.

The extension computes the file path to pass into the ehrql Docker container
like this (`out/extension.js`):

```js
const fileName = editor.document.fileName.replace(workspaceFolder.uri.fsPath + "/", "");
```

On Windows, `workspaceFolder.uri.fsPath` uses backslashes
(`C:\Users\...\CancerRefs`), but the code searches for that path followed by a
**forward slash**. Since the real file path never contains that exact
backslash+forward-slash combination, `.replace()` silently fails to match, and
`fileName` falls back to the entire original absolute Windows path. That
absolute Windows path (with spaces, backslashes, a drive letter) means
nothing inside the Linux Docker container the command runs in, so ehrql
reports the file as not existing.

Checked against the extension's source on GitHub
(`opensafely-core/opensafely-vscode`) on 2026-09-08: the bug is present in the
latest code on `main`, and there is no existing GitHub issue for it. It is a
genuine, currently-unfixed limitation of the extension on Windows — worth
filing an issue upstream if you have time.

## The fix

Patch the one line so it uses `path.relative()` instead of the naive string
replace, and normalises the result to forward slashes (the container expects
forward slashes regardless of host OS):

**Before:**
```js
const fileName = editor.document.fileName.replace(workspaceFolder.uri.fsPath + "/", "");
```

**After:**
```js
const fileName = path.relative(workspaceFolder.uri.fsPath, editor.document.fileName).split(path.sep).join('/');
```

`path` is already imported at the top of the file (`const path = __importStar(require("path"));`), so no other changes are needed.

## How to reapply this fix

The patch lives in the extension's **installed** files, not in this project's
git repo — so it is not tracked by version control, and **will be silently
overwritten whenever VS Code updates the extension** (locally, or in a fresh
Codespace/devcontainer). If "Debug ehrQL dataset" starts failing again with an
error showing a full absolute Windows path, redo this:

1. Find the installed extension folder. It's versioned, so the folder name
   changes on update:
   ```
   %USERPROFILE%\.vscode\extensions\bennettoxford.opensafely-<version>\out\extension.js
   ```
   e.g. `C:\Users\rebec\.vscode\extensions\bennettoxford.opensafely-1.3.3\out\extension.js`
   (list `%USERPROFILE%\.vscode\extensions` and look for the current
   `bennettoxford.opensafely-*` folder if the version has changed).

2. Search that file for this line (search for `fsPath + "/"`)):
   ```js
   const fileName = editor.document.fileName.replace(workspaceFolder.uri.fsPath + "/", "");
   ```

3. Replace it with:
   ```js
   const fileName = path.relative(workspaceFolder.uri.fsPath, editor.document.fileName).split(path.sep).join('/');
   ```

4. Reload the VS Code window (Ctrl+Shift+P → "Developer: Reload Window") so
   the extension picks up the change — extension code is loaded into memory
   at startup and won't pick up an on-disk edit otherwise.

5. Re-run "OpenSAFELY: Debug ehrQL dataset" to confirm it works.

### Before patching, check if it's already fixed upstream

It's worth checking whether a newer extension release has fixed this
properly before re-patching, since that would survive future updates:
- Check the extension's version/changelog in VS Code's Extensions panel, or
  https://github.com/opensafely-core/opensafely-vscode/releases
- Check open/closed issues at https://github.com/opensafely-core/opensafely-vscode/issues

If it's fixed upstream, just update the extension normally and skip the
manual patch.

## Workaround if you don't want to patch the extension

You can always run the same command ehrql runs, in a terminal, without
touching the extension — this doesn't hit the bug because you type the
relative path yourself:

```
opensafely exec ehrql:v1 debug analysis/dataset_definition.py --dummy-tables dummy_tables --display-format ascii
```

(`--display-format html` also works and matches what the VS Code panel
shows, but requires piping/saving the HTML somewhere to view it; `ascii`
prints straight to the terminal.)
