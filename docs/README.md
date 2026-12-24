# Whole documentation

| Question | Start here |
| --- | --- |
| How do I build, run and install Whole? | [Project README](../README.md) and [working rules](../AGENTS.md) |
| What ships, what comes next and what is unscheduled? | [Vision](VISION.md), [roadmap](ROADMAP.md), [ideas](IDEAS.md) |
| Which components should I use? | [Design system, Swift gallery and website checks](design/README.md) |
| What can a view display or send to an agent? | [View data](design/DATA-NEEDS.md) and [CLI contract](CLI.md) |
| Where do permissions, safety checks and services live? | [Architecture](STACK.md) and [diagram](architecture.svg) |
| What has been tested on an installed Mac? | [Dated acceptance evidence and pending checks](research/ACCEPTANCE.md) |

## Implementation references

- [Clean planning](research/CLEAN-PLAN-API.md) and [run results and receipts](research/CLEAN-RUN-API.md)
- [Agent skills](../Skills/) and [chat components](../Skills/whole/visuals.md)
- [Quick Capture geometry and OCR checks](research/QUICK-CAPTURE.md)

## Research and evidence

Read each report in the context of its date, build and fixtures. Use the current contracts above for shipping behavior.
Issue and pull request numbers in these reports come from the private repository Whole was first built in.

- **Performance** — [early acceptance and baselines](research/SKELETON.md), [idle cost](research/IDLE-COST.md), [disk scan](research/DISK-SCAN.md), [tree and rescans](research/DISK-TREE.md)
- **Safety** — [cleaning rules and lessons](research/CLEANING.md), [terminal approval limits](research/CLEAN-APPROVAL.md), [synthetic profiles](research/CLEAN-COVERAGE.md)
- **Tools** — [app quitting and measurement](research/FREE-RESOURCES.md), [network diagnostics](research/NETWORK-DIAGNOSE.md), [skill evaluation](research/AGENT-SKILLS.md)
