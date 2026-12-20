# Files Microsoft Project wrote

XML files saved by Microsoft Project itself, kept so PlanEngine can be checked
against real Project output (docs/CONFORMANCE.md, section 3.4). Personal file
properties (author, company, manager) are removed with
`Tools/conformance/clean_results.py`; everything else is as Project saved it.

| Folder | What | Project |
|---|---|---|
| `run1/` | The 114 conformance cases from the first macro run, 2026-12-19. Not an answer key: Project's import opened tasks with no work at 0 days (CONFORMANCE 3.5). | 16.0.20527.20112 |

`testRecalculatesFilesProjectWrote` opens each file, recalculates it and
reports every value that differs from what Project saved.
