---
name: office-report
description: Draft a structured Markdown report in the current directory from user notes and local files when the user asks to compile or summarise findings.
license: MIT
metadata:
  ely: '{"version":"1.0.0","permissions":{"files":{"read":["$CWD"],"write":["$CWD"]},"network":false}}'
---

Work only with materials provided by the user and files in the current directory. Do not run external programs or access the network.

## Steps

1. Read the user's notes and any relevant files in the current directory.
2. Organise the findings into a clear Markdown report with four sections: a title, an executive summary, key points, and a conclusion.
3. Save the report as a `.md` file in the current directory using a descriptive filename (or the filename the user requested).
4. Reply to the user with the exact filename written and a brief confirmation.

## Accuracy rules

- Use only facts, figures, and quotes present in the source materials.
- Never invent missing numbers or details; note any gaps explicitly instead.
