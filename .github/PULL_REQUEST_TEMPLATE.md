## What / 改了什么


## How it was checked / 怎么验证的
- [ ] `python3 -m unittest discover -s tests` passes
- [ ] Mapping rule changes are mirrored in `tools/healthxml.py` and covered by the fixture (or N/A)
- [ ] Tested on a real device: scanned = written + skipped + failed (or N/A)
- [ ] `DEVELOPMENT_TEAM = ""` in `project.pbxproj`; no health data, device or owner names in the diff
- [ ] `CHANGELOG.md` updated
