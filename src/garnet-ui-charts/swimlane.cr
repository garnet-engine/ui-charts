module Garnet::UI::Charts
  # One horizontal execution span on a swimlane.
  struct SwimlaneSpan
    getter lane : String
    getter kind : String # e.g. "fiber" | "work" | "evloop" | "wait" | "parked" | "idle" | "steal" | "marker"
    getter label : String
    getter start_tick : UInt64
    getter end_tick : UInt64

    def initialize(@lane, @kind, @label, @start_tick, @end_tick)
    end
  end

  # One legend entry displayed at the top-right of a `SwimlaneChart`, with an
  # optional detailed hover description shown in a floating tooltip bubble.
  struct SwimlaneLegendItem
    getter label : String
    getter color : Garnet::Color
    getter description : String?

    def initialize(@label, @color, @description = nil)
    end
  end

  # Fallback live lane utilization entry when high-frequency trace spans are absent.
  struct LiveLaneBar
    getter lane : String
    getter fraction : Float64
    getter status_text : String
    getter color : Garnet::Color

    def initialize(@lane, @fraction, @status_text, @color)
    end
  end

  # Multi-lane Gantt / swimlane timeline chart with a stable fixed sliding time window,
  # time-axis ruler, two-tier visual hierarchy (active work pops above low-profile
  # wait/idle baselines), per-lane active utilization readout, pause/freeze support,
  # scroll-wheel zoom & pan, vertical crosshair hover readout, and click-to-inspect.
  class SwimlaneChart
    getter entity : Entity
    property title : String
    property empty_message : String
    getter palette : Palette
    getter zoom : Float64 = 1.0
    getter pan : Float64 = 0.0 # normalized 0..1 offset back from the right edge (`now`)
    getter window_ns : UInt64? = nil
    getter? paused : Bool = false
    property hot_threshold_ns : UInt64 = 15_000_000_u64   # 15 ms continuous without yielding -> amber
    property stall_threshold_ns : UInt64 = 50_000_000_u64 # 50 ms continuous without yielding -> rose

    @family : Text::FontFamily
    @sans : Text::FontFamily
    @mono : Text::FontFamily
    @spans = [] of SwimlaneSpan
    @overlay_bands = [] of Tuple(UInt64, UInt64)
    @live_bars = [] of LiveLaneBar
    @anchor_tick : UInt64? = nil
    @legend = [] of SwimlaneLegendItem
    @custom_legend : Bool = false
    @legend_hits = [] of Tuple(Float64, Float64, Float64, Float64, SwimlaneLegendItem)
    @hover_pos : Tuple(Float32, Float32)? = nil
    @painted_spans = [] of Tuple(Float64, Float64, Float64, Float64, SwimlaneSpan)
    @on_select_span : (SwimlaneSpan -> Nil)? = nil
    @revision : UInt64 = 1_u64
    @cache = PaintHelpers::DrawingCache.new

    def self.default_legend(pal : Palette) : Array(SwimlaneLegendItem)
      [
        SwimlaneLegendItem.new(
          "Fiber", pal.emerald,
          "Cooperative fiber execution on an OS scheduler thread. Healthy fibers yield regularly for I/O, channels, or timers. Click any fiber block to inspect it."
        ),
        SwimlaneLegendItem.new(
          "Hot ≥15ms", pal.amber,
          "Unyielding fiber running continuously for ≥15 ms without yielding to the scheduler (outlined ≥50 ms). Long bursts can starve sibling fibers on the same thread."
        ),
        SwimlaneLegendItem.new(
          "Wait / I/O", pal.cyan,
          "Low-profile baseline while the thread waits in the kernel event loop (kqueue/epoll) for sockets, timers, pipes, or fiber wakeups."
        ),
        SwimlaneLegendItem.new(
          "Parked", pal.muted,
          "Idle OS worker thread parked by the Crystal scheduler because its local run queue is empty and no stealable work is available."
        ),
        SwimlaneLegendItem.new(
          "Steal", pal.violet,
          "Cross-thread work-stealing event where an idle scheduler pulled a queued fiber from a busier thread inside a Parallel execution context."
        ),
        SwimlaneLegendItem.new(
          "GC STW", pal.rose,
          "Global Stop-The-World Boehm GC pause freezing all Crystal threads simultaneously for conservative stack and heap marking and sweeping."
        ),
      ]
    end

    def initialize(
      @title : String,
      @family : Text::FontFamily,
      *,
      sans : Text::FontFamily? = nil,
      mono : Text::FontFamily? = nil,
      @empty_message : String = "No timeline spans captured yet.",
      @palette : Palette = Palette.dark,
      height : Float32 = 260_f32,
      @window_ns : UInt64? = 1_000_000_000_u64,
      test_id : String? = nil,
    )
      @sans = sans || @family
      @mono = mono || @family
      @legend = self.class.default_legend(@palette)
      @entity = Widgets.panel(Style.new(
        layout: L::Style.new(grow: 1_f32, min_width: 260_f32, height: L::Length.points(height), shrink: 0_f32),
        clip: true
      ))
      @entity << Interactive.new
      @entity << Semantics.new(:image, @title, test_id: test_id)
      @entity << WheelHandler.event { |wheel| handle_wheel(wheel) }
      @entity << ContentPaint.new { |canvas, width, paint_height| paint(canvas, width, paint_height) }

      state = @entity[Interactive].state
      state.on(:pointer_move) do |event|
        np = event.local_position
        if @hover_pos != np
          @hover_pos = np
          @revision &+= 1
        end
      end
      state.on(:hover_leave) do |_ev|
        if @hover_pos
          @hover_pos = nil
          @revision &+= 1
        end
      end
      state.on(:click) do |event|
        if (cb = @on_select_span) && (pt = event.local_position)
          if sp = span_at(pt[0].to_f64, pt[1].to_f64)
            selected = sp
            event.defer { cb.call(selected); nil }
          end
        end
      end
    end

    def on_select_span(&block : SwimlaneSpan -> Nil) : Nil
      @on_select_span = block
      @entity << CursorHint.new(:hand)
    end

    def palette=(@palette : Palette) : Nil
      @legend = self.class.default_legend(@palette) unless @custom_legend
      @revision &+= 1
    end

    def window_ns=(ns : UInt64?) : Nil
      return if @window_ns == ns
      @window_ns = ns
      @pan = 0.0
      @revision &+= 1
    end

    def paused=(value : Bool) : Nil
      return if @paused == value
      @paused = value
      @revision &+= 1
    end

    def legend=(entries : Array(SwimlaneLegendItem)) : Nil
      @legend = entries
      @custom_legend = true
      @revision &+= 1
    end

    def legend=(entries : Array(Tuple(String, Garnet::Color))) : Nil
      @legend = entries.map { |(lbl, col)| SwimlaneLegendItem.new(lbl, col) }
      @custom_legend = true
      @revision &+= 1
    end

    def legend=(entries : Array(Tuple(String, Garnet::Color, String))) : Nil
      @legend = entries.map { |(lbl, col, desc)| SwimlaneLegendItem.new(lbl, col, desc) }
      @custom_legend = true
      @revision &+= 1
    end

    def update(
      spans : Array(SwimlaneSpan),
      overlay_bands : Array(Tuple(UInt64, UInt64)) = [] of Tuple(UInt64, UInt64),
      live_bars : Array(LiveLaneBar) = [] of LiveLaneBar,
      *,
      anchor_tick : UInt64? = nil,
    ) : Nil
      return if @paused
      @spans = spans
      @overlay_bands = overlay_bands
      @live_bars = live_bars
      @anchor_tick = anchor_tick
      @revision &+= 1
    end

    def reset_view : Nil
      @zoom = 1.0
      @pan = 0.0
      @revision &+= 1
    end

    private def span_at(x : Float64, y : Float64) : SwimlaneSpan?
      # Iterate in reverse paint order so foreground fiber/steal spans win over background wait bars
      @painted_spans.reverse_each do |(rx, ry, rw, rh, sp)|
        return sp if x >= rx && x <= rx + rw && y >= ry && y <= ry + rh
      end
      nil
    end

    private def handle_wheel(wheel : Wheel) : Tuple(Float32, Float32)
      return {0_f32, 0_f32} if @spans.empty?
      if wheel.primary? || wheel.delta_x.abs < 0.01_f32
        factor = ::Math.exp(-wheel.delta_y.to_f64 * 0.04)
        @zoom = (@zoom * factor).clamp(1.0, 32.0)
        max_pan = (1.0 - 1.0 / @zoom).clamp(0.0, 1.0)
        @pan = @pan.clamp(0.0, max_pan)
      else
        max_pan = (1.0 - 1.0 / @zoom).clamp(0.0, 1.0)
        # Positive horizontal scroll pans back into history (away from `now`)
        @pan = (@pan - wheel.delta_x.to_f64 * 0.002 / @zoom).clamp(0.0, max_pan)
      end
      @revision &+= 1
      {wheel.delta_x, wheel.delta_y}
    end

    private def paint(canvas : Graphics::Recorder, width : Float32, height : Float32) : Nil
      @cache.draw(canvas, @revision, width, height) do |rec|
        paint_uncached(rec, width, height)
      end
    end

    private def paint_uncached(canvas : Graphics::Recorder, width : Float32, height : Float32) : Nil
      @painted_spans.clear
      @legend_hits.clear
      w = width.to_f64
      h = height.to_f64
      return unless w > 24 && h > 24

      PaintHelpers.paint_card(canvas, width, height, @palette)
      PaintHelpers.paint_text(canvas, @title, 16.0, 14.0, w * 0.45, @family, 12.5_f32, @palette.text)

      hovered_legend = draw_legend(canvas, w)

      pad_l = 132.0
      pad_r = 52.0
      pad_t = 56.0
      pad_b = 24.0
      pw = {w - pad_l - pad_r, 10.0}.max
      ph = {h - pad_t - pad_b, 10.0}.max

      if @spans.empty?
        paint_live_bars(canvas, pad_l, pad_t - 10.0, pw + (pad_r - 18.0), ph + 10.0, h)
        paint_legend_tooltip(canvas, hovered_legend, w, h) if hovered_legend
        return
      end

      lanes, full_end, vis_span, vis_end, vis_start, lane_h, plot_h = visible_window(ph)

      draw_ruler(canvas, pad_l, pad_t, pw, full_end, vis_span, vis_start, plot_h)

      # Right column header ("BUSY")
      PaintHelpers.paint_text_right(canvas, "ACTIVE", w - 12.0, pad_t - 16.0, @mono, 8.5_f32, @palette.muted)

      lane_index, lane_active_ns, lane_hot = draw_lane_labels(canvas, pad_l, pad_t, pw, lanes, lane_h)

      bg_spans, fg_spans = partition_visible_spans(vis_end, vis_start, lane_index)

      draw_wait_spans(canvas, pad_l, pad_t, pw, vis_span, vis_end, vis_start, lane_h, lane_index, bg_spans)

      draw_active_spans(canvas, pad_l, pad_t, pw, vis_span, vis_end, vis_start, lane_h, lane_index, lane_active_ns, lane_hot, fg_spans)

      draw_activity(canvas, w, pad_t, lanes, vis_span, lane_h, lane_active_ns, lane_hot)

      draw_overlays(canvas, pad_l, pad_t, pw, vis_span, vis_end, vis_start, plot_h)

      hovered_span = draw_hover(canvas, pad_l, pad_t, pw, plot_h)

      footer = span_footer(lanes, full_end, vis_span, hovered_span)
      PaintHelpers.paint_text(canvas, footer, pad_l, h - 16.0, pw + pad_r - 12.0, @mono, 9.5_f32, hovered_span ? @palette.text : @palette.muted)
      paint_legend_tooltip(canvas, hovered_legend, w, h) if hovered_legend
    end

    private def span_footer(lanes, full_end, vis_span, hovered_span)
      footer = if hs = hovered_span
                 dur_ns_u64 = hs.end_tick > hs.start_tick ? (hs.end_tick - hs.start_tick) : 0_u64
                 dur_ns = dur_ns_u64.to_f64
                 is_fiber = (hs.kind == "fiber" || hs.kind == "work")
                 kind_lbl = span_kind_label(hs, is_fiber, dur_ns_u64)
                 rel_ns = {full_end - hs.start_tick.to_f64, 0.0}.max
                 click_cue = (@on_select_span && is_fiber) ? " · click to inspect" : ""
                 "[#{hs.lane}] #{kind_lbl}: #{hs.label} · #{format_duration_ns(dur_ns)} (at -#{format_duration_ns(rel_ns)})#{click_cue}"
               else
                 "Window: #{format_duration_ns(vis_span)}  ·  #{lanes.size} threads  ·  Zoom #{@zoom.round(1)}x  (scroll to zoom, h-scroll to pan)"
               end
      footer
    end

    private def span_kind_label(hs, is_fiber, dur_ns_u64)
      kind_lbl = if is_fiber && dur_ns_u64 >= @stall_threshold_ns
                   "HOT LOOP (unyielding)"
                 elsif is_fiber && dur_ns_u64 >= @hot_threshold_ns
                   "Long Fiber (no yield)"
                 elsif is_fiber
                   "Fiber"
                 elsif hs.kind == "evloop" || hs.kind == "wait"
                   "Wait"
                 elsif hs.kind == "parked" || hs.kind == "idle"
                   "Parked"
                 elsif hs.kind == "steal" || hs.kind == "marker"
                   "Steal"
                 else
                   hs.kind
                 end
      kind_lbl
    end

    private def draw_hover(canvas, pad_l, pad_t, pw, plot_h)
      # Hover crosshair & hovered span highlight
      hovered_span : SwimlaneSpan? = nil
      if hp = @hover_pos
        hx = hp[0].to_f64
        hy = hp[1].to_f64
        if hx >= pad_l && hx <= pad_l + pw && hy >= pad_t && hy <= pad_t + plot_h
          PaintHelpers.fill_rect(canvas, hx, pad_t, 1.0, plot_h, @palette.text.with_alpha(0.35_f32))
          if sp = span_at(hx, hy)
            hovered_span = sp
            # Outline active span under cursor
            @painted_spans.reverse_each do |(rx, ry, rw, rh, cand)|
              if cand == sp && hx >= rx && hx <= rx + rw && hy >= ry && hy <= ry + rh
                PaintHelpers.stroke_rect(canvas, rx, ry, rw, rh, @palette.text, 1.4)
                break
              end
            end
          end
        end
      end
      hovered_span
    end

    private def draw_overlays(canvas, pad_l, pad_t, pw, vis_span, vis_end, vis_start, plot_h) : Nil
      # Pass 3: Global vertical overlay bands (e.g. GC Stop-The-World pauses)
      @overlay_bands.each do |band_start, band_end|
        next if band_end.to_f64 < vis_start || band_start.to_f64 > vis_end
        x1 = pad_l + ((band_start.to_f64.clamp(vis_start, vis_end) - vis_start) / vis_span) * pw
        x2 = pad_l + ((band_end.to_f64.clamp(vis_start, vis_end) - vis_start) / vis_span) * pw
        bw = {x2 - x1, 2.5}.max
        PaintHelpers.fill_rect(canvas, x1, pad_t, bw, plot_h, @palette.rose.with_alpha(0.28_f32))
        PaintHelpers.fill_rect(canvas, x1, pad_t - 2.0, bw, 3.0, @palette.rose)
      end
    end

    private def draw_activity(canvas, w, pad_t, lanes, vis_span, lane_h, lane_active_ns, lane_hot) : Nil
      # Per-lane active % readout along the right margin
      lanes.each_with_index do |_lane, idx|
        y = pad_t + idx.to_f64 * lane_h
        pct = (lane_active_ns[idx] / vis_span * 100.0).clamp(0.0, 100.0)
        pct_txt = if pct >= 10.0
                    "#{pct.round(0).to_i}%"
                  elsif pct >= 0.1
                    "#{pct.round(1)}%"
                  elsif lane_active_ns[idx] > 0.0
                    "<0.1%"
                  else
                    "0%"
                  end
        pct_col = if lane_hot[idx] || pct >= 70.0
                    @palette.amber
                  elsif pct >= 1.0
                    @palette.emerald
                  else
                    @palette.muted
                  end
        PaintHelpers.paint_text_right(canvas, pct_txt, w - 12.0, y + (lane_h - 10.5) / 2.0, @mono, 9.5_f32, pct_col)
      end
    end

    private def draw_active_spans(canvas, pad_l, pad_t, pw, vis_span, vis_end, vis_start, lane_h, lane_index, lane_active_ns, lane_hot, fg_spans) : Nil
      # Pass 2: Active fiber execution blocks & steal markers drawn crisply on top
      fg_spans.each do |span|
        idx = lane_index[span.lane]
        y = pad_t + idx.to_f64 * lane_h + 3.0
        bh = lane_h - 6.0
        s_clamped = span.start_tick.to_f64.clamp(vis_start, vis_end)
        e_clamped = span.end_tick.to_f64.clamp(vis_start, vis_end)
        x1 = pad_l + ((s_clamped - vis_start) / vis_span) * pw
        x2 = pad_l + ((e_clamped - vis_start) / vis_span) * pw

        if span.kind == "steal" || span.kind == "marker"
          bw = 3.0
          PaintHelpers.fill_rect(canvas, x1, y - 1.5, bw, bh + 3.0, @palette.violet)
          @painted_spans << {x1 - 2.0, y - 2.0, 7.0, bh + 4.0, span}
        else
          lane_active_ns[idx] += {e_clamped - s_clamped, 0.0}.max
          bw = {x2 - x1, 3.0}.max
          full_dur_ns = span.end_tick > span.start_tick ? (span.end_tick - span.start_tick) : 0_u64
          is_fiber = (span.kind == "fiber" || span.kind == "work")
          is_stall = is_fiber && full_dur_ns >= @stall_threshold_ns
          is_hot = is_fiber && full_dur_ns >= @hot_threshold_ns
          lane_hot[idx] = true if is_hot

          paint_fiber(canvas, x1, y, bw, bh, span, is_fiber, is_hot, is_stall, full_dur_ns)
          @painted_spans << {x1, y, bw, bh, span}
        end
      end
    end

    private def paint_fiber(canvas, x1, y, bw, bh, span, is_fiber, is_hot, is_stall, full_dur_ns) : Nil
      col = if is_hot
              @palette.amber
            elsif is_fiber
              @palette.emerald
            else
              @palette.amber
            end
      PaintHelpers.fill_rect(canvas, x1, y, bw, bh, col)
      if is_stall
        PaintHelpers.stroke_rect(canvas, x1, y, bw, bh, @palette.text.with_alpha(0.65_f32), 1.4)
      elsif is_hot
        PaintHelpers.stroke_rect(canvas, x1, y, bw, bh, @palette.text.with_alpha(0.30_f32), 1.0)
      end
      if bw > 44.0
        bar_txt = is_hot ? "! #{span.label} (#{format_duration_ns(full_dur_ns.to_f64)})" : span.label
        chars = ((bw - 8.0) / 6.2).to_i32.clamp(1, bar_txt.size)
        PaintHelpers.paint_text(canvas, bar_txt[0, chars], x1 + 4.0, y + (bh - 10.0) / 2.0, bw - 8.0, @mono, 9.0_f32, @palette.tooltip_bg)
      end
    end

    private def draw_wait_spans(canvas, pad_l, pad_t, pw, vis_span, vis_end, vis_start, lane_h, lane_index, bg_spans) : Nil
      # Pass 1: Low-profile wait / parked baselines so idle time recedes cleanly
      bg_spans.each do |span|
        idx = lane_index[span.lane]
        y = pad_t + idx.to_f64 * lane_h + 3.0
        bh = lane_h - 6.0
        s_clamped = span.start_tick.to_f64.clamp(vis_start, vis_end)
        e_clamped = span.end_tick.to_f64.clamp(vis_start, vis_end)
        x1 = pad_l + ((s_clamped - vis_start) / vis_span) * pw
        x2 = pad_l + ((e_clamped - vis_start) / vis_span) * pw
        bw = {x2 - x1, 1.5}.max

        is_parked = (span.kind == "parked" || span.kind == "idle")
        strip_h = is_parked ? {bh * 0.28, 4.0}.max : {bh * 0.36, 5.0}.max
        strip_y = y + bh - strip_h
        col = is_parked ? @palette.muted.with_alpha(0.24_f32) : @palette.cyan.with_alpha(0.32_f32)
        PaintHelpers.fill_rect(canvas, x1, strip_y, bw, strip_h, col)
        @painted_spans << {x1, y, bw, bh, span}
      end
    end

    private def partition_visible_spans(vis_end, vis_start, lane_index)
      # Partition visible spans into background (wait/idle) and foreground (active fiber/steal)
      bg_spans = [] of SwimlaneSpan
      fg_spans = [] of SwimlaneSpan
      @spans.each do |span|
        next unless lane_index.has_key?(span.lane)
        next if span.end_tick.to_f64 < vis_start || span.start_tick.to_f64 > vis_end
        if span.kind == "evloop" || span.kind == "wait" || span.kind == "parked" || span.kind == "idle"
          bg_spans << span
        else
          fg_spans << span
        end
      end
      {bg_spans, fg_spans}
    end

    private def draw_lane_labels(canvas, pad_l, pad_t, pw, lanes, lane_h)
      lane_index = {} of String => Int32
      lane_active_ns = Array(Float64).new(lanes.size, 0.0)
      lane_hot = Array(Bool).new(lanes.size, false)
      lanes.each_with_index do |lane, idx|
        lane_index[lane] = idx
        y = pad_t + idx.to_f64 * lane_h
        PaintHelpers.fill_rect(canvas, pad_l, y + 2.0, pw, lane_h - 4.0, @palette.surface_inner)
        short = lane.size > 16 ? "#{lane[0, 15]}…" : lane
        PaintHelpers.paint_text_right(canvas, short, pad_l - 8.0, y + (lane_h - 11.0) / 2.0, @mono, 9.5_f32, @palette.text)
      end
      {lane_index, lane_active_ns, lane_hot}
    end

    private def draw_ruler(canvas, pad_l, pad_t, pw, full_end, vis_span, vis_start, plot_h) : Nil
      # Top time axis ruler + subtle vertical gridlines
      ticks = 4
      (0..ticks).each do |i|
        frac = i.to_f64 / ticks.to_f64
        gx = pad_l + frac * pw
        tick_t = vis_start + frac * vis_span
        rel_ns = full_end - tick_t
        lbl = rel_ns <= 500.0 ? (@paused ? "0ms" : "now") : "-#{format_duration_ns(rel_ns)}"
        PaintHelpers.fill_rect(canvas, gx, pad_t - 3.0, 1.0, plot_h + 3.0, @palette.grid)
        if i == 0
          PaintHelpers.paint_text(canvas, lbl, gx, pad_t - 16.0, 60.0, @mono, 9.0_f32, @palette.muted)
        elsif i == ticks
          PaintHelpers.paint_text_right(canvas, lbl, gx, pad_t - 16.0, @mono, 9.0_f32, rel_ns <= 500.0 ? @palette.cyan : @palette.muted)
        else
          PaintHelpers.paint_text_centered(canvas, lbl, gx, pad_t - 16.0, @mono, 9.0_f32, @palette.muted)
        end
      end
    end

    private def visible_window(ph)
      lanes = @spans.map(&.lane).uniq!.sort!.first(12)
      data_max = @spans.max_of(&.end_tick)
      full_end_u64 = @anchor_tick.try { |a| a > data_max ? a : data_max } || data_max
      full_end = full_end_u64.to_f64
      full_start = if win = @window_ns
                     (full_end_u64 > win ? (full_end_u64 - win) : 0_u64).to_f64
                   else
                     @spans.min_of(&.start_tick).to_f64
                   end
      full_span = {full_end - full_start, 1.0}.max

      vis_span = full_span / @zoom
      vis_end = full_end - @pan * full_span
      vis_start = vis_end - vis_span

      lane_h = (ph / {lanes.size, 1}.max.to_f64).clamp(18.0, 32.0)
      plot_h = lanes.size.to_f64 * lane_h
      {lanes, full_end, vis_span, vis_end, vis_start, lane_h, plot_h}
    end

    private def draw_legend(canvas, w)
      # Legend top-right (with hover hitboxes for detailed tooltips)
      hovered_legend : Tuple(Float64, Float64, Float64, Float64, SwimlaneLegendItem)? = nil
      lx = w - 16.0
      @legend.reverse_each do |item|
        lw = PaintHelpers.measure_width(item.label, @sans, 10.0_f32).to_f64
        item_w = lw + 18.0
        item_x = lx - item_w
        hit = {item_x - 3.0, 11.0, item_w + 6.0, 20.0, item}
        @legend_hits << hit
        is_hov = if (hp = @hover_pos) && item.description
                   hx = hp[0].to_f64
                   hy = hp[1].to_f64
                   hx >= hit[0] && hx <= hit[0] + hit[2] && hy >= hit[1] && hy <= hit[1] + hit[3]
                 else
                   false
                 end
        if is_hov
          hovered_legend = hit
          PaintHelpers.fill_rect(canvas, hit[0], hit[1], hit[2], hit[3], @palette.surface_inner)
          PaintHelpers.stroke_rect(canvas, hit[0], hit[1], hit[2], hit[3], item.color.with_alpha(0.55_f32), 1.0)
        end
        PaintHelpers.paint_text_right(canvas, item.label, lx, 15.0, @sans, 10.0_f32, is_hov ? @palette.text : @palette.muted)
        PaintHelpers.fill_circle(canvas, lx - lw - 7.5, 20.5, 3.5, item.color)
        lx = item_x - 10.0
      end
      hovered_legend
    end

    private def paint_legend_tooltip(canvas : Graphics::Recorder,
                                     hit : Tuple(Float64, Float64, Float64, Float64, SwimlaneLegendItem),
                                     card_w : Float64, card_h : Float64) : Nil
      item = hit[4]
      desc = item.description
      return if !desc || desc.empty?

      HoverPopover.paint_on_canvas(
        canvas,
        hit[0] + hit[2] * 0.5, hit[1] + hit[3],
        4.0, 4.0, card_w - 4.0, card_h - 4.0,
        title: item.label,
        accent: item.color,
        palette: @palette,
        sans: @sans,
        bold: @family,
        mono: @mono,
        description: desc,
        min_width: 220.0,
        max_width: 276.0,
        prefer_below: true,
      )
    end

    private def format_duration_ns(ns : Float64) : String
      if ns >= 1_000_000_000.0
        "#{(ns / 1_000_000_000.0).round(2)}s"
      elsif ns >= 1_000_000.0
        ms = ns / 1_000_000.0
        ms >= 100.0 ? "#{ms.round(0).to_i}ms" : "#{ms.round(1)}ms"
      elsif ns >= 1_000.0
        us = ns / 1_000.0
        us >= 100.0 ? "#{us.round(0).to_i}µs" : "#{us.round(1)}µs"
      else
        "#{ns.round(0).to_i}ns"
      end
    end

    private def paint_live_bars(canvas : Graphics::Recorder, pad_l : Float64, pad_t : Float64, pw : Float64, ph : Float64, h : Float64) : Nil
      if @live_bars.empty?
        PaintHelpers.paint_text(canvas, @empty_message, pad_l, pad_t + ph * 0.45, pw, @family, 11.0_f32, @palette.muted)
        return
      end

      shown = @live_bars.first(10)
      lane_h = (ph / {shown.size, 1}.max.to_f64).clamp(18.0, 28.0)
      shown.each_with_index do |bar, idx|
        y = pad_t + idx.to_f64 * lane_h
        short = bar.lane.size > 16 ? "#{bar.lane[0, 15]}…" : bar.lane
        PaintHelpers.paint_text_right(canvas, short, pad_l - 8.0, y + (lane_h - 11.0) / 2.0, @mono, 9.5_f32, @palette.text)

        PaintHelpers.fill_rect(canvas, pad_l, y + 3.0, pw, lane_h - 6.0, @palette.surface_inner)
        bw = bar.fraction.clamp(0.0, 1.0) * pw
        if bw > 2.0
          PaintHelpers.fill_rect(canvas, pad_l, y + 3.0, bw, lane_h - 6.0, bar.color.with_alpha(0.45_f32))
        end
        PaintHelpers.paint_text(canvas, bar.status_text, pad_l + 8.0, y + (lane_h - 11.0) / 2.0, pw - 16.0, @mono, 9.5_f32, @palette.text)
      end

      PaintHelpers.paint_text(canvas, "Live lane snapshot — enable trace stream for nanosecond Gantt swimlanes", pad_l, h - 16.0, pw, @family, 9.5_f32, @palette.muted)
    end
  end
end
