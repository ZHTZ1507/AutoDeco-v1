# EdgeBloom 2.0.0 • GD 2.2091 / Geode 6.1.0

Replace src/main.cpp, mod.json and CMakeLists.txt in the existing repository. Keep the working artifact upload workflow. Alternatively use this whole folder as a repository, including .github. For a local build set GEODE_SDK to the 6.1.0 SDK and run `geode build` in this directory.

Download the platform artifact, extract the ZIP and replace the old edgebloom.auto_deco.geode in geode/mods with the new package while the game is closed. Do not install both versions.

Test first on a blank level. Place six adjacent default full squares (ID 1) several grid spaces above ground. Use Deco, choose a style with the arrows, tap a swatch or RGB. A style change resets both colors. Pillars toggles supports; Layer cycles Auto and 1-10. Occupied layers are rejected. Show all layers to inspect output. Repeat unchanged to check duplicate suppression, close and undo once, then redo, playtest and save/reload. Check RGB rendering against the swatches. Undo before changing styles: this is additive, not a replacement tool.

Only standard unscaled grid blocks ID 1 are scanned. Pillars extend up to 48 cells and stop at recognized blocks or ground. Objects are static, not linked to moving groups. Output uses per-object HSV on white; no level palette edits. The 10,000 object cap cancels before insertion. A lower game limit may yield partial results. Not compiled or playtested here.
