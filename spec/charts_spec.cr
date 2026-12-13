require "./spec_helper"

private def count_ops(drawing : Garnet::Graphics::Drawing) : Int32
  total = 0
  drawing.each do |op|
    if op.responds_to?(:content)
      total += count_ops(op.content)
    else
      total += 1
    end
  end
  total
end

describe Garnet::UI::Charts do
  it "lays out and draws TimeSeriesChart with hover crosshair" do
    family = chart_test_font
    pal = C::Palette.dark
    chart = C::TimeSeriesChart.new("CPU", family, unit: "%", test_id: "cpu-chart")
    chart.update([
      C::Series.new("Total", pal.cyan, [12.0, 24.5, 48.0, 31.2, 62.0]),
      C::Series.new("Sys", pal.amber, [3.0, 5.0, 11.0, 7.0, 14.0], fill: false),
    ])

    root = Garnet::UI::Root.new(chart.entity)
    router = Garnet::UI::Router.new
    begin
      frame = root.layout(600_f32, 200_f32)
      base_ops = count_ops(frame.drawing)
      base_ops.should be > 5

      router.present(frame)
      router.move(300_f32, 100_f32)
      frame2 = root.layout(600_f32, 200_f32)
      count_ops(frame2.drawing).should be > base_ops
    ensure
      router.close
      root.close
    end
  end

  it "lays out and draws HeatmapChart with rolling time window and hover popover" do
    family = chart_test_font
    pal = C::Palette.dark
    now_ms = 1_700_000_060_000_i64
    chart = C::HeatmapChart.new(
      "Request duration distribution",
      family,
      unit: " ms",
      right_label: "http.server.request.duration μ 42.0 ms",
      palette: pal,
      test_id: "latency-heatmap",
    )
    cols = [
      C::HeatmapColumn.new(now_ms - 40_000_i64, [2_u64, 5_u64, 3_u64, 1_u64], "38.0 ms"),
      C::HeatmapColumn.new(now_ms - 20_000_i64, [1_u64, 8_u64, 6_u64, 2_u64], "51.0 ms"),
      C::HeatmapColumn.new(now_ms, [3_u64, 4_u64, 2_u64, 0_u64], "29.0 ms"),
    ]
    chart.update(cols, [10.0, 50.0, 250.0], window_ms: 60_000_i64, window_end_ms: now_ms)

    root = Garnet::UI::Root.new(chart.entity)
    router = Garnet::UI::Router.new
    begin
      frame = root.layout(600_f32, 196_f32)
      base_ops = count_ops(frame.drawing)
      base_ops.should be > 5

      # Hover over middle column (~x=400, y=100) to trigger bucket highlight + HoverPopover
      router.present(frame)
      router.move(400_f32, 100_f32)
      frame2 = root.layout(600_f32, 196_f32)
      count_ops(frame2.drawing).should be > base_ops
    ensure
      router.close
      root.close
    end
  end

  it "lays out and draws StackedBarChart, HistogramChart, SwimlaneChart, TopologyGrid, and MetricCard" do
    family = chart_test_font
    pal = C::Palette.dark

    bars = C::StackedBarChart.new("Pauses", family, unit: " ms")
    bars.update(
      [C::BarCategory.new("Mark", pal.amber), C::BarCategory.new("Sweep", pal.cyan)],
      [C::StackedBar.new("#1", 4.2, [3.0, 1.0]), C::StackedBar.new("#2", 8.5, [6.2, 2.1])]
    )

    hist = C::HistogramChart.new("Allocations", family)
    hist.update(
      ["<=32B", "64B", "256B"],
      [120_u64, 45_u64, 10_u64],
      C::SplitRatio.new("Pointer", 300.0, pal.amber, "Atomic", 700.0, pal.emerald),
      [C::RankedItem.new("worker-1", "1.2 MiB", 1200.0)]
    )

    swim = C::SwimlaneChart.new("Timeline", family)
    swim.update(
      [
        C::SwimlaneSpan.new("DEFAULT-0", "fiber", "worker-1", 1000_u64, 4000_u64),
        C::SwimlaneSpan.new("DEFAULT-1", "steal", "stole<-DEFAULT-0", 2500_u64, 2600_u64),
      ],
      [{3000_u64, 3400_u64}]
    )

    topo = C::TopologyGrid.new("Contexts", family)
    topo.update([
      C::TopologyGroup.new("workers", "Parallel", pal.violet, "Threads 4/4", [
        C::TopologyNode.new("workers-0", pal.emerald, 0.25, "q:4"),
      ]),
    ])

    kpi = C::MetricCard.new("Memory", family, accent: pal.emerald)
    kpi.update("42 MiB", "Live heap", [20.0, 28.0, 35.0, 42.0])

    container = Garnet::UI.build(family) do |gui|
      gui.column(gap: 8, padding: 8) do
        gui.add(kpi.entity)
        gui.add(bars.entity)
        gui.add(hist.entity)
        gui.add(swim.entity)
        gui.add(topo.entity)
      end
    end

    root = Garnet::UI::Root.new(container)
    begin
      frame = root.layout(900_f32, 1100_f32)
      count_ops(frame.drawing).should be > 40
    ensure
      root.close
    end
  end

  it "dispatches StackedBarChart#on_select on bar click" do
    family = chart_test_font
    pal = C::Palette.dark
    bars = C::StackedBarChart.new("GC Pauses", family, unit: " ms")
    selected : String? = nil
    bars.on_select { |b| selected = b.label }
    bars.update(
      [C::BarCategory.new("Mark", pal.amber), C::BarCategory.new("Sweep", pal.cyan)],
      [C::StackedBar.new("#1", 4.2, [3.0, 1.0]), C::StackedBar.new("#2", 8.5, [6.2, 2.1])]
    )

    root = Garnet::UI::Root.new(bars.entity)
    router = Garnet::UI::Router.new
    begin
      frame = root.layout(600_f32, 220_f32)
      router.present(frame)
      # Second bar sits in right half of plot area [60..582]
      router.move(450_f32, 120_f32)
      router.down
      router.up
      selected.should eq("#2")
    ensure
      router.close
      root.close
    end
  end

  it "dispatches HistogramChart#on_select_ranked on ranked item click" do
    family = chart_test_font
    hist = C::HistogramChart.new("Allocations", family)
    selected : String? = nil
    hist.on_select_ranked { |item| selected = item.label }
    hist.update(
      ["<=32B", "64B"],
      [120_u64, 45_u64],
      nil,
      [C::RankedItem.new("worker-1", "1.2 MiB", 1200.0), C::RankedItem.new("worker-2", "600 KiB", 600.0)]
    )

    root = Garnet::UI::Root.new(hist.entity)
    router = Garnet::UI::Router.new
    begin
      frame = root.layout(700_f32, 210_f32)
      router.present(frame)
      # Right-hand ranked list starts around 58% of width
      router.move(520_f32, 74_f32)
      router.down
      router.up
      selected.should eq("worker-1")
    ensure
      router.close
      root.close
    end
  end

  it "dispatches TopologyGrid#on_select and #on_adjust separately" do
    family = chart_test_font
    pal = C::Palette.dark
    topo = C::TopologyGrid.new("Contexts", family, auto_height: true, row_height: 150_f32)
    selected : String? = nil
    adjusted : Tuple(String, Int32)? = nil
    topo.on_select { |group| selected = group.title }
    topo.on_adjust { |group, delta| adjusted = {group.title, delta} }
    topo.update([
      C::TopologyGroup.new("workers", "Parallel", pal.violet, "4/4 thr · 8 fib", [
        C::TopologyNode.new("workers-0", pal.emerald, 0.25, "q:4"),
      ], stepper_label: "4"),
    ])

    root = Garnet::UI::Root.new(topo.entity)
    router = Garnet::UI::Router.new
    begin
      frame = root.layout(600_f32, 260_f32)
      router.present(frame)

      # Click card body -> on_select only
      router.move(200_f32, 110_f32)
      router.down
      router.up
      selected.should eq("workers")
      adjusted.should be_nil

      # Click '+' stepper button near card top-right -> on_adjust(+1) only
      selected = nil
      router.move(550_f32, 57_f32)
      router.down
      router.up
      adjusted.should eq({"workers", 1})
      selected.should be_nil
    ensure
      router.close
      root.close
    end
  end

  it "supports SwimlaneChart fixed window, pause, and on_select_span" do
    family = chart_test_font
    swim = C::SwimlaneChart.new("Timeline", family, window_ns: 1_000_000_000_u64)
    clicked : String? = nil
    swim.on_select_span { |span| clicked = span.label }

    base = 10_000_000_000_u64
    swim.update([
      C::SwimlaneSpan.new("workers-0", "evloop", "evloop(block)", base, base + 500_000_000_u64),
      C::SwimlaneSpan.new("workers-0", "fiber", "worker-7", base + 500_000_000_u64, base + 900_000_000_u64),
    ], anchor_tick: base + 1_000_000_000_u64)

    # Freezing ignores subsequent updates
    swim.paused = true
    swim.update([
      C::SwimlaneSpan.new("workers-0", "fiber", "other-fiber", base, base + 1_000_000_000_u64),
    ], anchor_tick: base + 1_000_000_000_u64)

    root = Garnet::UI::Root.new(swim.entity)
    router = Garnet::UI::Router.new
    begin
      frame = root.layout(700_f32, 220_f32)
      router.present(frame)
      # Plot area spans x=[132..648]; worker-7 spans 50%..90% -> x ~ 490, lane 0 y ~ 70
      router.move(490_f32, 70_f32)
      router.down
      router.up
      clicked.should eq("worker-7")

      # Hovering a top-right legend item displays its explanatory tooltip bubble
      base_ops = count_ops(root.layout(700_f32, 220_f32).drawing)
      router.move(665_f32, 20_f32)
      hover_ops = count_ops(root.layout(700_f32, 220_f32).drawing)
      hover_ops.should be > base_ops
    ensure
      router.close
      root.close
    end
  end

  it "draws OverviewStrip with stacked bars, trend line, legend bar, and structured hover popover" do
    family = chart_test_font
    pal = C::Palette.dark
    overview = C::OverviewStrip.new(family, palette: pal)
    overview.span_ms = 100.0
    overview.trend_color = pal.violet
    overview.trend_peak_label = "Alloc peak 64 KB"
    overview.buckets = [
      C::OverviewBucket.new(
        index: 0, start_ms: 0.0, end_ms: 50.0,
        segments: [C::OverviewSegment.new(20.0, pal.emerald), C::OverviewSegment.new(10.0, pal.cyan)],
        trend_value: 32_768.0,
        tip_title: "0 ms – 50 ms",
        tip_accent: pal.emerald,
        tip_rows: [C::HoverRow.new(pal.emerald, "Fiber", "20 ms"), C::HoverRow.new(pal.violet, "Alloc", "32 KB", line_swatch: true)]
      ),
      C::OverviewBucket.new(
        index: 1, start_ms: 50.0, end_ms: 100.0,
        segments: [C::OverviewSegment.new(35.0, pal.emerald), C::OverviewSegment.new(5.0, pal.rose)],
        marker_color: pal.rose,
        trend_value: 65_536.0,
        tip_title: "50 ms – 100 ms",
        tip_accent: pal.rose,
        tip_rows: [C::HoverRow.new(pal.rose, "GC", "5 ms")]
      ),
    ]

    legend_host = Garnet::UI::Widgets.panel(Garnet::UI::Style.new(
      layout: Garnet::Layout::Style.new(direction: :row, gap: 8_f32, align: :center, shrink: 0_f32)
    ))
    C::LegendBar.populate(legend_host, "OVERVIEW", [
      C::LegendItem.new("Fiber", pal.emerald),
      C::LegendItem.new("Allocations", pal.violet, line: true),
    ], sans: family, palette: pal)

    strip_host = Garnet::UI::Widgets.panel(Garnet::UI::Style.new(
      layout: Garnet::Layout::Style.new(height: Garnet::Layout::Length.points(78_f32), shrink: 0_f32),
      clip: true, rounded_clip: false
    ))
    overview.attach(strip_host)

    container = Garnet::UI.build(family) do |gui|
      gui.column(gap: 6, padding: 6) do
        gui.add(legend_host)
        gui.add(strip_host)
      end
    end
    popover = C::HoverPopover.create(container)

    root = Garnet::UI::Root.new(container)
    router = Garnet::UI::Router.new
    begin
      frame = root.layout(600_f32, 160_f32)
      count_ops(frame.drawing).should be > 15
      router.present(frame)
      router.move(450_f32, 60_f32)
      tip = overview.hover_tip || fail "Expected an overview tooltip"
      C::HoverPopover.populate(popover, tip, sans: family, palette: pal, title_test_id: "test-hover-title")
      pos = C::HoverPopover.position(container, tip)
      pos[0].should be >= 8_f32
    ensure
      router.close
      root.close
    end
  end

  it "draws FlameTimeline with hover-focused directional flows, spotlight dimming, and PinnedTable sort" do
    family = chart_test_font
    pal = C::Palette.dark
    flame = C::FlameTimeline.new(family, palette: pal)
    flame.span_ms = 20.0
    sp1 = C::FlameSpan.new(
      1_u64, "t0", "producer", 1.0, 5.0, 0, pal.emerald,
      tip_subtitle: "5.0 ms",
      tip_rows: [
        C::HoverRow.new(pal.emerald, "Track", "Worker 0"),
        C::HoverRow.new(nil, "Duration", "5.0 ms"),
      ],
      hot: true
    )
    sp2 = C::FlameSpan.new(2_u64, "t1", "consumer", 6.0, 8.0, 0, pal.cyan, baseline_ratio: 0.36_f32, active: false)
    flame.tracks = [
      C::FlameTrack.new("t0", "Worker 0", pal.emerald, [sp1], 1, 5.0),
      C::FlameTrack.new("t1", "Worker 1", pal.cyan, [sp2], 1, 8.0),
    ]
    flame.flows = [C::FlameFlow.new(10_u64, "t0", 4.0, "t1", 6.0, "consumer")]
    flame.overlay_bands = [C::FlameBand.new(4.5, 5.5, pal.rose)]
    flame.scroll_y_provider = -> { 12_f32 }
    flame.selected_span = sp1

    host = Garnet::UI::Widgets.panel(Garnet::UI::Style.new(
      layout: Garnet::Layout::Style.new(height: Garnet::Layout::Length.points(flame.total_height), shrink: 0_f32),
      clip: true, rounded_clip: false
    ))
    flame.attach(host)

    cols = [
      C::TableColumn.new("Start", width: 80_f32),
      C::TableColumn.new("Duration", width: 80_f32, default_desc: true),
      C::TableColumn.new("Name", grow: true),
    ]
    C::PinnedTable.next_sort(cols, 0, true, 1).should eq({1, false})
    C::PinnedTable.next_sort(cols, 1, false, 1).should eq({1, true})

    hdr = Garnet::UI::Widgets.panel(Garnet::UI::Style.new(layout: Garnet::Layout::Style.new(direction: :column, shrink: 0_f32)))
    clicked_col = -1
    C::PinnedTable.populate_header(hdr, cols, sort_col: 0, sort_asc: true, font: family, palette: pal) { |column| clicked_col = column }
    scroll = C::PinnedTable.rows_scroll_view(max_height: 120_f32)

    container = Garnet::UI.build(family) do |gui|
      gui.column(gap: 4) do
        gui.add(host)
        gui.add(hdr)
        gui.add(scroll)
      end
    end
    popover = C::HoverPopover.create(container)

    root = Garnet::UI::Root.new(container)
    router = Garnet::UI::Router.new
    begin
      frame = root.layout(700_f32, 340_f32)
      count_ops(frame.drawing).should be > 20
      router.present(frame)
      # Hover sp1 (x ~ 1.0..6.0 of 20ms -> ~100px, y = ruler 22 + 2 + header 24 + 3 + 10 = 61)
      router.move(120_f32, 60_f32)
      frame = root.layout(700_f32, 340_f32)
      router.present(frame)
      t = flame.hover_tip || fail "Expected a flame timeline tooltip"
      t.subtitle.should eq("5.0 ms")
      t.rows.map(&.label).should eq(["Track", "Duration", "Outgoing flows"])
      t.rows.last.line_swatch.should be_true
      C::HoverPopover.populate(popover, t, sans: family, palette: pal)
      popover.children.size.should be >= 5
    ensure
      router.close
      root.close
    end
  end

  it "preserves isolated spikes across every sliding-window shift during downsampling" do
    # Verify a single spike at ANY index in a 120-point series is NEVER dropped
    # when downsampled to 72 points (no aliasing/flickering).
    120.times do |spike_idx|
      vals = Array(Float64).new(120, 1.0)
      vals[spike_idx] = 25.0
      ts = Array(Int64).new(120) { |i| i.to_i64 * 500_i64 }

      ds = C::PaintHelpers.downsample(vals, 72)
      ds.size.should eq(72)
      ds.max.should eq(25.0)

      ds_v, ds_t = C::PaintHelpers.downsample_with_timestamps(vals, ts, 72)
      ds_v.size.should eq(72)
      ds_t.size.should eq(72)
      peak_pos = ds_v.index!(25.0)
      ds_t[peak_pos].should eq(spike_idx.to_i64 * 500_i64)
    end
  end

  it "configures MetricCard progressive backdrop blur and gradient fade independently" do
    family = chart_test_font
    pal = C::Palette.dark
    has_blur_op = uninitialized Proc(Garnet::Graphics::Drawing, Bool)
    has_blur_op = ->(d : Garnet::Graphics::Drawing) : Bool do
      d.any? do |op|
        op.is_a?(Garnet::Graphics::ProgressiveBlurOp) ||
          op.is_a?(Garnet::Graphics::BackdropBlurOp) ||
          (op.responds_to?(:content) && has_blur_op.call(op.content))
      end
    end

    # 1. Default: both progressive blur and gradient fade enabled
    card = C::MetricCard.new("Heap", family, palette: pal)
    card.backdrop_blur.should_not be_nil
    card.backdrop_fade.should_not be_nil
    card.update("64 MB", "live", [10.0, 22.0, 18.0, 35.0, 28.0])
    root = Garnet::UI::Root.new(card.entity)
    begin
      frame_both = root.layout(260_f32, 94_f32)
      has_blur_op.call(frame_both.drawing).should be_true
      ops_both = count_ops(frame_both.drawing)

      # 2. Blur only (gradient fade disabled)
      card.backdrop_fade = nil
      frame_blur_only = root.layout(260_f32, 94_f32)
      has_blur_op.call(frame_blur_only.drawing).should be_true
      count_ops(frame_blur_only.drawing).should be < ops_both

      # 3. Gradient fade only (blur disabled)
      card.backdrop_blur = nil
      card.backdrop_fade = C::GradientFade.new(start_alpha: 0.9_f32)
      frame_fade_only = root.layout(260_f32, 94_f32)
      has_blur_op.call(frame_fade_only.drawing).should be_false

      # 4. Neither blur nor fade
      card.backdrop_fade = nil
      frame_neither = root.layout(260_f32, 94_f32)
      has_blur_op.call(frame_neither.drawing).should be_false
      count_ops(frame_neither.drawing).should be < count_ops(frame_fade_only.drawing)
    ensure
      root.close
    end

    # 5. BoxStyle independently supports backdrop_blur alongside fill/gradient
    glass_panel = Garnet::UI::Widgets.panel(Garnet::UI::Style.new(
      layout: Garnet::Layout::Style.new(width: Garnet::Layout::Length.points(180_f32), height: Garnet::Layout::Length.points(64_f32))
    ))
    glass_panel << Garnet::UI::BoxStyle.new(
      fill: pal.surface.with_alpha(0.6_f32),
      radius: 10_f32,
      backdrop_blur: Garnet::Graphics::BackdropBlur.progressive(6_f32, 0_f32, 0_f32, 1_f32, 0_f32, normalized: true)
    )
    glass_root = Garnet::UI::Root.new(glass_panel)
    begin
      frame = glass_root.layout(200_f32, 80_f32)
      has_blur_op.call(frame.drawing).should be_true
    ensure
      glass_root.close
    end
  end

  it "supports optional drag range selection on TimeSeriesChart and HeatmapChart (disabled by default)" do
    family = chart_test_font
    pal = C::Palette.dark
    end_ms = 1_700_000_060_000_i64
    win_ms = 60_000_i64
    start_ms = end_ms - win_ms

    # Default TimeSeriesChart has no drag cursor hint or range selection
    plain = C::TimeSeriesChart.new("Plain", family)
    plain.entity[Garnet::UI::CursorHint]?.should be_nil

    # Opt-in TimeSeriesChart invokes on_range_select and on_drag_change
    selected : Tuple(Int64, Int64)? = nil
    drag_events = [] of Bool
    ts_chart = C::TimeSeriesChart.new(
      "CPU",
      family,
      on_range_select: ->(s : Int64, e : Int64) { selected = {s, e} },
      on_drag_change: ->(active : Bool) { drag_events << active },
    )
    ts_chart.entity[Garnet::UI::CursorHint]?.should_not be_nil
    ts_chart.update(
      [C::Series.new("cpu", pal.cyan, [10.0, 40.0, 25.0])],
      timestamps_ms: [start_ms + 5_000_i64, start_ms + 30_000_i64, end_ms],
      window_ms: win_ms,
      window_end_ms: end_ms,
    )

    root = Garnet::UI::Root.new(ts_chart.entity)
    router = Garnet::UI::Router.new
    begin
      frame = root.layout(600_f32, 200_f32)
      base_ops = count_ops(frame.drawing)
      router.present(frame)

      router.move(150_f32, 100_f32)
      router.down
      router.move(450_f32, 100_f32)
      drag_frame = root.layout(600_f32, 200_f32)
      count_ops(drag_frame.drawing).should be > base_ops
      router.up

      drag_events.should eq([true, false])
      sel = selected.should_not be_nil
      sel[0].should be_close(start_ms + 15_000_i64, 1_500_i64)
      sel[1].should be_close(start_ms + 45_000_i64, 1_500_i64)
    ensure
      router.close
      root.close
    end

    # Opt-in HeatmapChart invokes on_range_select on drag
    hm_selected : Tuple(Int64, Int64)? = nil
    hm_chart = C::HeatmapChart.new(
      "Latency",
      family,
      on_range_select: ->(s : Int64, e : Int64) { hm_selected = {s, e} },
    )
    hm_chart.update(
      [
        C::HeatmapColumn.new(start_ms + 10_000_i64, [2_u64, 4_u64]),
        C::HeatmapColumn.new(end_ms - 10_000_i64, [1_u64, 6_u64]),
      ],
      [10.0],
      window_ms: win_ms,
      window_end_ms: end_ms,
    )

    hm_root = Garnet::UI::Root.new(hm_chart.entity)
    hm_router = Garnet::UI::Router.new
    begin
      frame = hm_root.layout(600_f32, 200_f32)
      hm_router.present(frame)
      hm_router.move(300_f32, 100_f32)
      hm_router.down
      hm_router.move(120_f32, 100_f32) # right-to-left drag also supported
      hm_router.up

      hsel = hm_selected.should_not be_nil
      hsel[0].should be < hsel[1]
      hsel[0].should be_close(start_ms + 12_000_i64, 1_500_i64)
      hsel[1].should be_close(start_ms + 30_000_i64, 1_500_i64)
    ensure
      hm_router.close
      hm_root.close
    end
  end
end
