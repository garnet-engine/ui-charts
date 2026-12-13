module Garnet::UI::Charts
  # One plotted data series in a `TimeSeriesChart`.
  struct Series
    getter name : String
    getter color : Garnet::Color
    getter values : Array(Float64)
    getter? fill : Bool

    def initialize(@name, @color, @values, @fill = true)
    end
  end

  # Interactive multi-series area & line chart with auto-scaled Y ticks, live latest-value legend,
  # independently configurable left-edge progressive blur (`backdrop_blur`) and gradient fade
  # (`backdrop_fade`) behind inset Y-axis labels, and pointer hover crosshair with sample readout.
  class TimeSeriesChart
    DEFAULT_AXIS_FADE = GradientFade.new(
      extent: 0.18_f32,
      min_width: 86_f32,
      max_width: 112_f32,
      start_alpha: 0.72_f32,
      mid_alpha: 0.48_f32,
      tail_alpha: 0.14_f32,
      end_alpha: 0.0_f32,
    )
    DEFAULT_AXIS_BLUR = Graphics::BackdropBlur.progressive(
      4.5_f32,
      0_f32, 0_f32,
      96_f32, 0_f32,
      start_strength: 1_f32,
      end_strength: 0_f32,
      steps: 3,
      normalized: false,
    )

    getter entity : Entity
    property title : String
    property subtitle : String
    property unit : String
    property min_ceiling : Float64
    getter palette : Palette
    getter backdrop_fade : GradientFade?
    getter backdrop_blur : Graphics::BackdropBlur?
    property on_range_select : Proc(Int64, Int64, Nil)? = nil
    property on_drag_change : Proc(Bool, Nil)? = nil

    @family : Text::FontFamily
    @sans : Text::FontFamily
    @mono : Text::FontFamily
    @series = [] of Series
    @timestamps_ms : Array(Int64)? = nil
    @window_ms : Int64? = nil
    @window_end_ms : Int64? = nil
    @end_label : String = "now"
    @hover_x : Float32? = nil
    @dragging : Bool = false
    @drag_start_x : Float32? = nil
    @drag_current_x : Float32? = nil
    @last_width : Float32 = 0_f32
    @revision : UInt64 = 1_u64
    @cache = PaintHelpers::DrawingCache.new

    def initialize(
      @title : String,
      @family : Text::FontFamily,
      *,
      sans : Text::FontFamily? = nil,
      mono : Text::FontFamily? = nil,
      @unit : String = "",
      @min_ceiling : Float64 = 10.0,
      @subtitle : String = "",
      @palette : Palette = Palette.dark,
      @backdrop_fade : GradientFade? = DEFAULT_AXIS_FADE,
      @backdrop_blur : Graphics::BackdropBlur? = DEFAULT_AXIS_BLUR,
      @on_range_select : Proc(Int64, Int64, Nil)? = nil,
      @on_drag_change : Proc(Bool, Nil)? = nil,
      height : Float32 = 190_f32,
      test_id : String? = nil,
    )
      @sans = sans || @family
      @mono = mono || @family
      @entity = Widgets.panel(Style.new(
        layout: L::Style.new(grow: 1_f32, min_width: 240_f32, height: L::Length.points(height), shrink: 0_f32),
        clip: true
      ))
      @entity << Interactive.new
      if @on_range_select
        @entity << CursorHint.new(hover: CursorShape::Crosshair, drag: CursorShape::Crosshair)
      end
      @entity << Semantics.new(:image, @title, test_id: test_id)
      @entity << ContentPaint.new { |canvas, width, paint_height| paint(canvas, width, paint_height) }
      wire_hover
    end

    def palette=(@palette : Palette) : Nil
      @revision &+= 1
    end

    def backdrop_fade=(@backdrop_fade : GradientFade?) : Nil
      @revision &+= 1
    end

    def backdrop_blur=(@backdrop_blur : Graphics::BackdropBlur?) : Nil
      @revision &+= 1
    end

    def update(
      series : Array(Series),
      subtitle : String = @subtitle,
      *,
      timestamps_ms : Array(Int64)? = nil,
      window_ms : Int64? = nil,
      window_end_ms : Int64? = nil,
      end_label : String = "now",
    ) : Nil
      @series = series.map { |series_item| Series.new(series_item.name, series_item.color, PaintHelpers.downsample(series_item.values, 140), series_item.fill?) }
      @timestamps_ms = timestamps_ms ? PaintHelpers.downsample_i64(timestamps_ms, 140) : nil
      @window_ms = window_ms
      @window_end_ms = window_end_ms
      @end_label = end_label
      @subtitle = subtitle
      @revision &+= 1
    end

    def self.project_x(ts_ms : Int64, start_ts : Int64, win_ms : Int64, plot_l : Float64, pw : Float64) : Float32
      frac_x = (ts_ms - start_ts).to_f64 / win_ms.to_f64
      (plot_l + frac_x * pw).to_f32
    end

    def self.unproject_x(x : Float32, start_ts : Int64, win_ms : Int64, plot_l : Float64, pw : Float64) : Int64
      frac = ((x.to_f64 - plot_l) / pw).clamp(0.0, 1.0)
      start_ts + (frac * win_ms.to_f64).round.to_i64
    end

    private def wire_hover : Nil
      state = @entity[Interactive].state
      state.on(:pointer_down) { |event| handle_pointer_down(event) }
      state.on(:pointer_move) { |event| handle_pointer_move(event) }
      state.on(:pointer_up) { |event| handle_pointer_up(event) }
      state.on(:pointer_cancel) { |_event| cancel_drag }
      state.on(:hover_leave) { |_event| clear_hover }
    end

    private def clamp_plot_x(x : Float32) : Float32
      width = @last_width > 24_f32 ? @last_width : 240_f32
      x.clamp(2_f32, {width - 2_f32, 12_f32}.max)
    end

    private def handle_pointer_down(event : Event) : Nil
      return unless @on_range_select
      _, win_ms, use_time_x, _, _ = series_window
      return unless use_time_x && win_ms > 0
      return unless pt = event.local_position
      cx = clamp_plot_x(pt[0])
      @dragging = true
      @drag_start_x = cx
      @drag_current_x = cx
      @on_drag_change.try &.call(true)
      @revision &+= 1
    end

    private def handle_pointer_move(event : Event) : Nil
      return unless pt = event.local_position
      if @dragging && @on_range_select
        cx = clamp_plot_x(pt[0])
        if @drag_current_x != cx
          @drag_current_x = cx
          @revision &+= 1
        end
      elsif @hover_x != pt[0]
        @hover_x = pt[0]
        @revision &+= 1
      end
    end

    private def handle_pointer_up(event : Event) : Nil
      return unless @dragging
      sx = @drag_start_x
      ex = event.local_position.try { |pos| clamp_plot_x(pos[0]) } || @drag_current_x
      cancel_drag
      emit_range_selection(event, sx, ex)
    end

    private def emit_range_selection(event : Event, sx : Float32?, ex : Float32?) : Nil
      return unless (cb = @on_range_select) && sx && ex
      return unless (ex - sx).abs >= 6_f32 && @last_width > 24_f32
      _, win_ms, use_time_x, end_ts, start_ts = series_window
      return unless use_time_x && win_ms > 0
      pw = {@last_width.to_f64 - 4.0, 10.0}.max
      x0, x1 = sx <= ex ? {sx, ex} : {ex, sx}
      t0 = TimeSeriesChart.unproject_x(x0, start_ts, win_ms, 2.0, pw)
      t1 = {TimeSeriesChart.unproject_x(x1, start_ts, win_ms, 2.0, pw), end_ts}.min
      event.defer { cb.call(t0, t1) } if t1 > t0
    end

    private def cancel_drag : Nil
      return unless @dragging
      @dragging = false
      @drag_start_x = nil
      @drag_current_x = nil
      @on_drag_change.try &.call(false)
      @revision &+= 1
    end

    private def clear_hover : Nil
      return unless @hover_x
      @hover_x = nil
      @revision &+= 1
    end

    private def paint(canvas : Graphics::Recorder, width : Float32, height : Float32) : Nil
      @cache.draw(canvas, @revision, width, height) do |rec|
        paint_uncached(rec, width, height)
      end
    end

    private def paint_uncached(canvas : Graphics::Recorder, width : Float32, height : Float32) : Nil
      @last_width = width
      w = width.to_f64
      h = height.to_f64
      return unless w > 24 && h > 24

      shadow = PaintHelpers.text_shadow_color(@palette)

      # Layer 1: Card surface fill
      PaintHelpers.paint_card_fill(canvas, width, height, @palette, radius: 10_f32)

      # Edge-to-edge plot geometry (horizontal full-bleed inside border; vertical
      # data range runs from pad_t down to zero_y with area gradients tapering to base_y).
      plot_l = 2.0
      plot_r = w - 2.0
      pad_t = 38.0
      base_y = (h - 2.0).to_f32
      zero_y = h - 6.0
      pw = {plot_r - plot_l, 10.0}.max
      ph = {zero_y - pad_t, 10.0}.max

      max_v, max_n = series_extent

      # Layer 2-4: Horizontal gridlines, layered vertical alpha-gradient fills, and crisp polylines
      # (optionally progressively blurred along the left Y-axis edge).
      steps = 4
      ts, win_ms, use_time_x, end_ts, start_ts = series_window

      draw_plot_layers = ->(c : Graphics::Recorder) do
        (1..steps).each do |i|
          frac = i.to_f64 / steps.to_f64
          y = pad_t + ph * (1.0 - frac)
          PaintHelpers.grid_h_line(c, plot_l, plot_r, y, @palette.grid)
        end

        paint_values(c, max_n, plot_l, plot_r, pad_t, base_y, pw, ph, max_v, ts, win_ms, use_time_x, start_ts)
      end

      if (blur = @backdrop_blur) && max_n >= 2
        card_mesh = PaintHelpers.card_mesh(width, height, radius: 10_f32)
        canvas.progressive_blur(blur, width, height, mesh: card_mesh) do
          draw_plot_layers.call(canvas)
        end
      else
        draw_plot_layers.call(canvas)
      end

      # Layer 5 (independent): Optional left-edge gradient fade scrim behind Y-axis labels
      if (fade = @backdrop_fade) && max_n >= 2
        scrim_grad = fade.to_gradient(w, @palette.surface)
        PaintHelpers.fill_card_gradient(canvas, width, height, scrim_grad, radius: 10_f32)
      end

      # Layer 6: Crisp rounded card border on top of edge-to-edge chart fills
      PaintHelpers.paint_card_border(canvas, width, height, @palette.border, radius: 10_f32)

      draw_legend(canvas, w, shadow)

      draw_axes(canvas, w, h, shadow, pad_t, ph, max_v, steps)

      if max_n == 0 || (max_n < 2 && !use_time_x)
        PaintHelpers.paint_text_centered_shadowed(canvas, "Waiting for samples…", w * 0.5, pad_t + ph * 0.44, @family, 11.0_f32, @palette.muted, shadow)
        return
      end

      draw_interaction_overlay(canvas, shadow, h, plot_l, plot_r, pad_t, pw, ph, max_v, max_n, ts, win_ms, use_time_x, end_ts, start_ts)
    end

    private def draw_interaction_overlay(canvas, shadow, h, plot_l, plot_r, pad_t, pw, ph, max_v, max_n, ts, win_ms, use_time_x, end_ts, start_ts) : Nil
      if @dragging && (sx = @drag_start_x) && (ex = @drag_current_x) && (ex - sx).abs >= 3_f32
        draw_range_selection(canvas, shadow, sx, ex, plot_l, pw, pad_t, ph, win_ms, use_time_x, start_ts)
      else
        draw_crosshair(canvas, h, plot_l, plot_r, pad_t, pw, ph, max_v, max_n, ts, win_ms, use_time_x, end_ts, start_ts)
      end
    end

    private def draw_range_selection(canvas, shadow, sx : Float32, ex : Float32, plot_l : Float64, pw : Float64, pad_t : Float64, ph : Float64, win_ms : Int64, use_time_x : Bool, start_ts : Int64) : Nil
      x0, x1 = sx <= ex ? {sx.to_f64, ex.to_f64} : {ex.to_f64, sx.to_f64}
      sel_w = x1 - x0
      return if sel_w < 2.0
      accent = @series.first?.try(&.color) || @palette.cyan
      PaintHelpers.fill_rect(canvas, x0, pad_t, sel_w, ph, accent.with_alpha(0.16_f32))
      PaintHelpers.fill_rect(canvas, x0, pad_t, 1.5, ph, accent.with_alpha(0.85_f32))
      PaintHelpers.fill_rect(canvas, x1 - 1.5, pad_t, 1.5, ph, accent.with_alpha(0.85_f32))
      if use_time_x && win_ms > 0 && sel_w >= 28.0
        t0 = TimeSeriesChart.unproject_x(x0.to_f32, start_ts, win_ms, plot_l, pw)
        t1 = TimeSeriesChart.unproject_x(x1.to_f32, start_ts, win_ms, plot_l, pw)
        span_lbl = PaintHelpers.format_window_ms({t1 - t0, 1_i64}.max)
        PaintHelpers.paint_text_centered_shadowed(canvas, span_lbl, x0 + sel_w * 0.5, pad_t + 8.0, @mono, 10.0_f32, @palette.text, shadow)
      end
    end

    private def paint_values(c, max_n, plot_l, plot_r, pad_t, base_y, pw, ph, max_v, ts, win_ms, use_time_x, start_ts) : Nil
      if max_n >= 2
        filled_count = @series.count { |series_item| series_item.fill? && series_item.values.size >= 2 }
        top_alpha = filled_count > 2 ? 0.20_f32 : (filled_count > 1 ? 0.24_f32 : 0.30_f32)
        mid_alpha = filled_count > 2 ? 0.06_f32 : (filled_count > 1 ? 0.08_f32 : 0.10_f32)

        plotted = project_series(plot_l, pad_t, base_y, pw, ph, max_v, ts, win_ms, use_time_x, start_ts)

        paint_area_fills(pad_t, base_y, c, top_alpha, mid_alpha, plotted)

        plotted.each do |(s, xs, ys, _top_y)|
          PaintHelpers.stroke_polyline(c, xs, ys, 1.8_f32, s.color)
        end
      elsif max_n == 1 && use_time_x && ts
        paint_single_samples(plot_l, plot_r, pad_t, pw, ph, max_v, ts, win_ms, start_ts, c)
      end
    end

    private def draw_crosshair(canvas, h, plot_l, plot_r, pad_t, pw, ph, max_v, max_n, ts, win_ms, use_time_x, end_ts, start_ts) : Nil
      # Layer 7: Interactive hover crosshair & tooltip readout
      if hx = @hover_x
        if hx >= plot_l && hx <= plot_r
          frac = ((hx.to_f64 - plot_l) / pw).clamp(0.0, 1.0)
          idx = 0
          cx = plot_l + frac * pw
          age_line : String? = nil

          if use_time_x && ts && !ts.empty?
            best_i = nearest_sample_index(ts, frac, win_ms, start_ts, end_ts)
            return if best_i < 0
            idx = best_i.clamp(0, max_n - 1)
            frac_x = ((ts[idx] - start_ts).to_f64 / win_ms.to_f64).clamp(0.0, 1.0)
            cx = plot_l + frac_x * pw
            rel_ms = {end_ts - ts[idx], 0_i64}.max
            age_line = rel_ms < 500 ? @end_label : "-#{PaintHelpers.format_window_ms(rel_ms)}"
          else
            idx = (frac * (max_n - 1)).round.to_i.clamp(0, max_n - 1)
            cx = plot_l + (idx.to_f64 / (max_n - 1).to_f64) * pw
          end

          PaintHelpers.fill_rect(canvas, cx - 0.5, pad_t, 1.0, ph, @palette.crosshair)

          # Highlight dots & build structured HoverPopover-style readout
          rows = [] of HoverRow
          @series.each do |series_item|
            if idx < series_item.values.size
              v = series_item.values[idx]
              cy = pad_t + ph - (v.clamp(0.0, max_v) / max_v) * ph
              PaintHelpers.fill_circle(canvas, cx, cy, 3.5, series_item.color)
              rows << HoverRow.new(series_item.color, series_item.name, "#{PaintHelpers.format_number(v)}#{@unit}", line_swatch: true)
            end
          end

          unless rows.empty?
            HoverPopover.paint_on_canvas(
              canvas,
              cx, pad_t + 6.0,
              plot_l, pad_t, plot_r, h - 6.0,
              title: @title,
              accent: @series.first?.try(&.color) || @palette.cyan,
              palette: @palette,
              sans: @sans,
              bold: @family,
              mono: @mono,
              subtitle: age_line,
              rows: rows,
              min_width: 158.0,
              max_width: 240.0,
            )
          end
        end
      end
    end

    private def nearest_sample_index(ts, frac, win_ms, start_ts, end_ts) : Int32
      target_ts = start_ts + (frac * win_ms.to_f64).round.to_i64
      best_i = -1
      best_d = Int64::MAX
      ts.each_with_index do |timestamp, time_index|
        next if timestamp < start_ts || timestamp > end_ts
        d = (timestamp - target_ts).abs
        if d < best_d
          best_d = d
          best_i = time_index
        end
      end
      best_i
    end

    private def draw_axes(canvas, w, h, shadow, pad_t, ph, max_v, steps) : Nil
      # Inset Y-axis labels tucked right below each horizontal gridline
      (1..steps).each do |i|
        frac = i.to_f64 / steps.to_f64
        y = pad_t + ph * (1.0 - frac)
        label = "#{PaintHelpers.format_number(max_v * frac)}#{@unit}"
        PaintHelpers.paint_text_shadowed(canvas, label, 12.0, y + 3.0, 88.0, @mono, 9.5_f32, @palette.muted, shadow)
      end

      # Inset rolling window X-axis labels along the bottom edge
      if w_ms = @window_ms
        if w_ms > 0
          axis_y = h - 19.0
          PaintHelpers.paint_text_shadowed(canvas, "-#{PaintHelpers.format_window_ms(w_ms)}", 12.0, axis_y, 64.0, @mono, 9.0_f32, @palette.muted, shadow)
          PaintHelpers.paint_text_centered_shadowed(canvas, "-#{PaintHelpers.format_window_ms(w_ms // 2)}", w * 0.5, axis_y, @mono, 9.0_f32, @palette.muted, shadow)
          PaintHelpers.paint_text_right_shadowed(canvas, @end_label, w - 12.0, axis_y, @mono, 9.0_f32, @palette.cyan, shadow)
        end
      end
    end

    private def draw_legend(canvas, w, shadow) : Nil
      # Layer 6: Inset shadowed header, legend, and axis labels
      tw = PaintHelpers.paint_text_shadowed(canvas, @title, 14.0, 12.0, w * 0.55, @family, 12.5_f32, @palette.text, shadow)
      unless @subtitle.empty?
        PaintHelpers.paint_text_shadowed(canvas, @subtitle, 14.0 + tw + 10.0, 13.5, w * 0.3, @mono, 10.0_f32, @palette.muted, shadow)
      end

      # Right-aligned live legend
      lx = w - 14.0
      @series.reverse_each do |series_item|
        val_str = series_item.values.empty? ? "—" : "#{PaintHelpers.format_number(series_item.values.last)}#{@unit}"
        lbl = "#{series_item.name} #{val_str}"
        lw = PaintHelpers.paint_text_right_shadowed(canvas, lbl, lx, 13.0, @mono, 10.0_f32, @palette.text, shadow)
        lx -= lw + 10.0
        PaintHelpers.fill_circle(canvas, lx + 3.5, 18.5, 3.5, series_item.color)
        lx -= 12.0
      end
    end

    private def paint_single_samples(plot_l, plot_r, pad_t, pw, ph, max_v, ts, win_ms, start_ts, c) : Nil
      @series.each do |series_item|
        next if series_item.values.empty?
        px = TimeSeriesChart.project_x(ts.unsafe_fetch(0), start_ts, win_ms, plot_l, pw).to_f64
        py = pad_t + ph - (series_item.values.unsafe_fetch(0).clamp(0.0, max_v) / max_v) * ph
        if px >= plot_l - 4.0 && px <= plot_r + 4.0
          PaintHelpers.fill_circle(c, px, py, 3.0, series_item.color)
        end
      end
    end

    private def paint_area_fills(pad_t, base_y, c, top_alpha, mid_alpha, plotted) : Nil
      plotted.each do |(s, xs, ys, top_y)|
        next unless s.fill?
        grad_top = {top_y - 2_f32, pad_t.to_f32}.max
        if base_y - grad_top > 2_f32
          area_grad = Graphics::LinearGradient.new(
            0_f32, grad_top,
            0_f32, base_y,
            [
              Graphics::GradientStop.new(0.0_f32, s.color.with_alpha(top_alpha)),
              Graphics::GradientStop.new(0.62_f32, s.color.with_alpha(mid_alpha)),
              Graphics::GradientStop.new(0.94_f32, s.color.with_alpha(0.0_f32)),
              Graphics::GradientStop.new(1.0_f32, s.color.with_alpha(0.0_f32)),
            ]
          )
          PaintHelpers.fill_area_strip(c, xs, ys, base_y, s.color, gradient: area_grad)
        else
          PaintHelpers.fill_area_strip(c, xs, ys, base_y, s.color.with_alpha(mid_alpha))
        end
      end
    end

    private def project_series(plot_l, pad_t, base_y, pw, ph, max_v, ts, win_ms, use_time_x, start_ts)
      plotted = Array(Tuple(Series, Array(Float32), Array(Float32), Float32)).new(@series.size)
      @series.each do |series_item|
        vals = series_item.values
        next if vals.size < 2
        n = vals.size
        step_x = pw / (n - 1).to_f64
        xs = Array(Float32).new(n)
        ys = Array(Float32).new(n)
        top_y = base_y
        vals.each_with_index do |v, idx|
          px = if use_time_x && ts && idx < ts.size
                 # Do NOT clamp to [0, 1] — let aging segments cross plot_l cleanly
                 # and be clipped by the card's `clip: true` bounds as they flow out the left!
                 TimeSeriesChart.project_x(ts.unsafe_fetch(idx), start_ts, win_ms, plot_l, pw)
               else
                 (plot_l + idx.to_f64 * step_x).to_f32
               end
          py = (pad_t + ph - (v.clamp(0.0, max_v) / max_v) * ph).to_f32
          xs << px
          ys << py
          top_y = py if py < top_y
        end
        plotted << {series_item, xs, ys, top_y}
      end
      plotted
    end

    private def series_window
      ts = @timestamps_ms
      win_ms = @window_ms || 0_i64
      use_time_x = !!(ts && win_ms > 0 && !ts.empty? && (ts.last > 0 || (@window_end_ms || 0_i64) > 0))
      end_ts = if use_time_x && ts
                 if w_end = @window_end_ms
                   w_end > 0 ? w_end : ts.last
                 else
                   ts.last
                 end
               else
                 0_i64
               end
      start_ts = use_time_x ? (end_ts - win_ms) : 0_i64
      {ts, win_ms, use_time_x, end_ts, start_ts}
    end

    private def series_extent
      # Compute Y ceiling
      max_v = @min_ceiling
      max_n = 0
      @series.each do |series_item|
        max_n = series_item.values.size if series_item.values.size > max_n
        series_item.values.each { |v| max_v = v if v.finite? && v > max_v }
      end
      max_v = PaintHelpers.nice_ceiling(max_v * 1.12)
      {max_v, max_n}
    end
  end
end
