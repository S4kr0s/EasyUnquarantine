# Contributing

Thanks for helping with EasyUnquarantine. Bug reports, ideas and pull requests are welcome.

- **Bugs and ideas:** open an issue with the template. For bugs, give your macOS version, EasyUnquarantine version (EasyUnquarantine → About EasyUnquarantine) and Mac model.
- **Security problems:** report them privately, as SECURITY.md describes, not as an issue.
- **Pull requests:** keep them small and focused, and describe what you tested. Run `swift build`, `swift test`, `Tests/BuildScriptTests.sh` and `Tests/ReleaseScriptTests.sh` first; they must pass with no new warnings.
- **The admin retry:** never build a shell command from file names. The script that runs as root is a constant; paths go through the hashed request file (SECURITY.md).
- **Text in the UI:** every new string goes into `Resources/en.lproj` and `Resources/de.lproj` (`LocalizationTests` fails on a missing one). If you don't speak German, add the English text in both and say so in the PR.

By contributing you agree that your work is licensed under the GPL-3.0, like the rest of EasyUnquarantine.
