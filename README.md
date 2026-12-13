# garnet-ui-charts

GPU-accelerated, interactive data visualization widgets for [Garnet UI](https://github.com/garnet-engine/ui).

## Widgets

- `Garnet::UI::Charts::TimeSeriesChart` — Multi-series area/line chart with auto-scaled ticks, live value legend, optional vertical event markers, and interactive hover crosshair & readout.
- `Garnet::UI::Charts::StackedBarChart` — Multi-segment stacked bar chart (ideal for phase breakdowns, latency waterfalls) with percentile summary and hover inspection.
- `Garnet::UI::Charts::HistogramChart` — Bucketed bar histogram with optional proportional split bar and top-N ranked horizontal bars.
- `Garnet::UI::Charts::SwimlaneChart` — Multi-lane Gantt / timeline canvas with vertical overlay bands, point markers, mouse-wheel zoom & pan, and hover readout.
- `Garnet::UI::Charts::TopologyGrid` — Grouped node/worker status card grid with status indicators, capacity metadata, and per-item progress/queue bars.
- `Garnet::UI::Charts::MetricCard` — KPI summary card with accent value, subtitle, and optional live sparkline.

- `Garnet::UI::Charts::HeatmapChart` displays bucket counts over a rolling time window. Hover a cell to inspect the count, interval and optional summary.
- `Garnet::UI::Charts::OverviewStrip` combines stacked activity bands with a trend line and range selection.
- `Garnet::UI::Charts::FlameTimeline` displays nested spans and highlights their incoming and outgoing flows.
- `Garnet::UI::Charts::PinnedTable` keeps sortable headers visible as the user scrolls.

For examples of creating charts, supplying samples and handling pointer input, see [the widget specs](spec/charts_spec.cr).

## Testing

```sh
export SHARDS_OVERRIDE=/path/to/garnet/shard.override.yml
shards install
crystal spec
```
