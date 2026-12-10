# Machine dashboard

Live CPU, RAM, swap, load, temperature and memory-pressure charts for two Ubuntu laptops:
**main** (runs the collector) and **worker** (reached over NetBird + SSH).

- `index.html`: the dashboard (GitHub Pages, branch `main`). It reads `metrics.json` from the `data` branch.
- `collector.sh`: runs every minute from cron on the main laptop. It samples both machines, keeps 24 h of history
  in `~/.local/state/machine-dashboard/metrics.json`, and every 2 minutes force-pushes that file to the
  `data` branch as a single commit (no history build-up).

Published data contains only numbers, CPU model and OS version: no hostnames, IPs or usernames.
The page updates only while the main laptop is on and online.
