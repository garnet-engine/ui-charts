# garnet-ui-charts

GPU-accelerated, interactive data visualization widgets for [Garnet UI](https://github.com/garnet-engine/ui).

## Widgets

- `Garnet::UI::Charts::TimeSeriesChart` — Multi-series area/line chart with auto-scaled ticks, live value legend, optional vertical event markers, and interactive hover crosshair & readout.
- `Garnet::UI::Charts::StackedBarChart` — Multi-segment stacked bar chart (ideal for phase breakdowns, latency waterfalls) with percentile summary and hover inspection.
- `Garnet::UI::Charts::HistogramChart` — Bucketed bar histogram with optional proportional split bar and top-N ranked horizontal bars.
- `Garnet::UI::Charts::SwimlaneChart` — Multi-lane Gantt / timeline canvas with vertical overlay bands, point markers, mouse-wheel zoom & pan, and hover readout.
- `Garnet::UI::Charts::TopologyGrid` — Grouped node/worker status card grid with status indicators, capacity metadata, and per-item progress/queue bars.
- `Garnet::UI::Charts::MetricCard` — KPI summary card with accent value, subtitle, and optional live sparkline.

## Testing

```sh
export SHARDS_OVERRIDE=/path/to/garnet/shard.override.yml
shards install
crystal spec
```
