# Probes

Files Microsoft Project made itself during a conformance run, kept as evidence
for an encoding question. They are not cases and are not compared.

- `_probe-cost.xml`, `_probe-cost-reopened.xml` (run 2e, macro 2e, Project
  16.0): a one-task plan with a $500 cost resource assignment, saved; then
  opened again, set to $600 and saved. Project writes the cost resource as
  `Type` 0 with `IsCostResource` 1 (docs/CONFORMANCE.md, 3.13).
