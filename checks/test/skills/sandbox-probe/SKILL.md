---
name: sandbox-probe
description: Probes the Skill sandbox in the skill-sandbox VM test.
metadata:
  ely: '{"version":"1.0.0","permissions":{"files":{"read":["$CWD"],"write":["$HOME/out"]},"programs":["bash","busctl","unshare","perl"],"network":false,"memory":{"read":["terminal"],"write":[]},"intents":{"read":true,"write":false}}}'
---

Runs the probes the skill-sandbox VM test hands it.
