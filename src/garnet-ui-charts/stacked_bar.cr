module Garnet::UI::Charts
  # Legend entry for one stacked bar phase/segment.
  struct BarCategory
    getter name : String
    getter color : Garnet::Color

    def initialize(@name, @color)
    end
  end

  # One stacked bar sample containing values corresponding to each `BarCategory`.
  struct StackedBar
    getter label : String
    getter total : Float64
    getter segments : Array(Float64)
    getter timestamp_ms : Int64

    def initialize(@label, @total, @segments, @timestamp_ms = 0_i64)
    end
  end

  # Edge-to-edge stacked vertical bar chart (e.g. GC Stop-The-World pause phase waterfall,
  # frame timing breakdown) with inset shadowed axes, independently configurable left-edge
  # progressive glass blur (`backdrop_blur`) and gradient fade (`backdrop_fade`), percentile
  # summary readout, and `HoverPopover`-styled bar breakdown tooltip.
  class StackedBarChart
    DEFAULT_AXIS_FADE = TimeSeriesChart::DEFAULT_AXIS_FADE
    DEFAULT_AXIS_BLUR = TimeSeriesChart::DEFAULT_AXIS_BLUR

    getter entity : Entity
    property title : String
    property unit : String
    property empty_message : String
    getter palette : Palette
    getter backdrop_fade : GradientFade?
    getter backdrop_blur : Graphics::BackdropBlur?

    @family : Text::FontFamily
    @sans : Text::FontFamily
    @mono : Text::FontFamily
    @categories = [] of BarCategory
    @bars = [] of StackedBar
    @window_ms : Int64? = nil
    @anchor_ts_ms : Int64? = nil
    @painted_bars = [] of Tuple(Float64, Float64, StackedBar) # {center_x, width, bar}
    @hover_x : Float32? = nil
    @last_width : Float64 = 0.0
    @selected_label : String? = nil
    @on_select : (StackedBar -> Nil)? = nil
    @revision : UInt64 = 1_u64
    @cache = PaintHelpers::DrawingCache.new

    def initialize(
      @title : String,
      @family : Text::FontFamily,
      *,
      sans : Text::FontFamily? = nil,
      mono : Text::FontFamily? = nil,
      @unit : String = " ms",
      @empty_message : String = "No events recorded yet.",
      @palette : Palette = Palette.dark,
      @backdrop_fade : GradientFade? = DEFAULT_AXIS_FADE,
      @backdrop_blur : Graphics::BackdropBlur? = DEFAULT_AXIS_BLUR,
      height : Float32 = 220_f32,
      test_id : String? = nil,
    )
      @sans = sans || @family
      @mono = mono || @family
      @entity = Widgets.panel(Style.new(
        layout: L::Style.new(grow: 1_f32, min_width: 240_f32, height: L::Length.points(height), shrink: 0_f32),
        clip: true
      ))
      @entity << Interactive.new
      @entity << Semantics.new(:image, @title, test_id: test_id)
      @entity << ContentPaint.new { |canvas, width, paint_height| paint(canvas, width, paint_height) }

      state = @entity[Interactive].state
      state.on(:pointer_move) do |event|
        nx = event.local_position.try(&.[0])
        if @hover_x != nx
          @hover_x = nx
          @revision &+= 1
        end
      end
      state.on(:hover_leave) do |_ev|
        if @hover_x
          @hover_x = nil
          @revision &+= 1
        end
      end
      state.on(:click) do |event|
        if (cb = @on_select) && (pt = event.local_position)
          if bar = bar_at(pt[0].to_f64)
            selected = bar
            event.defer { cb.call(selected); nil }
          end
        end
      end
    end

    def on_select(&block : StackedBar -> Nil) : Nil
      @on_select = block
      @entity << CursorHint.new(:hand)
    end

    def selected_label : String?
      @selected_label
    end

    def selected_label=(label : String?) : Nil
      return if @selected_label == label
      @selected_label = label
      @revision &+= 1
    end

    private def visible_bars : Array(StackedBar)
      if win = @window_ms
        return @bars if @bars.empty? || win <= 0
        end_ts = @anchor_ts_ms || @bars.last.timestamp_ms
        start_ts = end_ts - win
        filtered = @bars.select { |b| b.timestamp_ms >= start_ts && b.timestamp_ms <= end_ts }
        return filtered.size > 240 ? filtered[-240..] : filtered
      end
      @bars.size > 80 ? @bars[-80..] : @bars
    end

    private def bar_at(lx : Float64) : StackedBar?
      if !@painted_bars.empty?
        best : StackedBar? = nil
        best_dist = 18.0
        @painted_bars.each do |(cx, bw, bar)|
          dist = (lx - cx).abs
          if dist <= {bw * 0.65, best_dist}.max && dist < best_dist
            best_dist = dist
            best = bar
          end
        end
        return best if best
      end
      visible = visible_bars
      return if visible.empty? || @last_width <= 24.0
      plot_l = 2.0
      pw = {@last_width - 4.0, 10.0}.max
      return unless lx >= plot_l && lx <= plot_l + pw
      slot = pw / visible.size.to_f64
      idx = ((lx - plot_l) / slot).floor.to_i.clamp(0, visible.size - 1)
      visible[idx]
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

    def update(categories : Array(BarCategory), bars : Array(StackedBar), *, window_ms : Int64? = nil, anchor_ts_ms : Int64? = nil) : Nil
      @categories = categories
      @bars = bars
      @window_ms = window_ms
      @anchor_ts_ms = anchor_ts_ms
      @revision &+= 1
    end

    private def paint(canvas : Graphics::Recorder, width : Float32, height : Float32) : Nil
      @cache.draw(canvas, @revision, width, height) do |rec|
        paint_uncached(rec, width, height)
      end
    end

    private def paint_uncached(canvas : Graphics::Recorder, width : Float32, height : Float32) : Nil
      w = width.to_f64
      h = height.to_f64
      @last_width = w
      return unless w > 24 && h > 24

      shadow = PaintHelpers.text_shadow_color(@palette)

      # Layer 1: Card surface fill
      PaintHelpers.paint_card_fill(canvas, width, height, @palette, radius: 10_f32)

      # Edge-to-edge plot geometry matching TimeSeriesChart
      plot_l = 2.0
      plot_r = w - 2.0
      pad_t = 38.0
      base_y = h - 2.0
      pw = {plot_r - plot_l, 10.0}.max
      ph = {base_y - pad_t, 10.0}.max

      visible, use_time_x, end_ts, max_v, steps, slot = layout_bars(plot_l, pw)

      hovered_idx = hovered_bar_index(plot_l, plot_r, visible, use_time_x, slot)

      draw_bars(canvas, width, height, plot_l, plot_r, pad_t, base_y, ph, visible, use_time_x, max_v, steps, slot, hovered_idx)

      # Layer 4 (independent): Optional left-edge gradient fade scrim behind Y-axis labels
      if (fade = @backdrop_fade) && !visible.empty?
        scrim_grad = fade.to_gradient(w, @palette.surface)
        PaintHelpers.fill_card_gradient(canvas, width, height, scrim_grad, radius: 10_f32)
      end

      # Layer 5: Crisp rounded card border on top of edge-to-edge bars
      PaintHelpers.paint_card_border(canvas, width, height, @palette.border, radius: 10_f32)

      draw_summary(canvas, w, shadow, visible)

      draw_axes(canvas, w, h, shadow, pad_t, ph, visible, max_v, steps)

      if visible.empty?
        PaintHelpers.paint_text_centered_shadowed(canvas, @empty_message, w * 0.5, pad_t + ph * 0.44, @family, 11.0_f32, @palette.muted, shadow)
        return
      end

      draw_bar_tip(canvas, h, plot_l, plot_r, pad_t, use_time_x, end_ts, hovered_idx)
    end

    private def draw_bar_tip(canvas, h, plot_l, plot_r, pad_t, use_time_x, end_ts, hovered_idx) : Nil
      # Layer 7: Structured HoverPopover-style bar breakdown tooltip
      if hi = hovered_idx
        bx, _bw, bar = @painted_bars[hi]
        age : String? = nil
        if use_time_x && bar.timestamp_ms > 0
          rel_ms = {end_ts - bar.timestamp_ms, 0_i64}.max
          age = rel_ms < 500 ? "now" : "-#{PaintHelpers.format_window_ms(rel_ms)}"
        end

        accent = @palette.amber
        best_seg = 0.0
        rows = [] of HoverRow
        rows << HoverRow.new(nil, "Total Pause", "#{PaintHelpers.format_number(bar.total)}#{@unit}")
        known = 0.0
        bar.segments.each_with_index do |val, segment_index|
          next if val <= 0.0
          known += val
          if cat = @categories[segment_index]?
            if val > best_seg
              best_seg = val
              accent = cat.color
            end
            rows << HoverRow.new(cat.color, cat.name, "#{PaintHelpers.format_number(val)}#{@unit}")
          end
        end
        rem = (bar.total - known).clamp(0.0..)
        if rem > 0.001
          rows << HoverRow.new(@palette.muted, "Other", "#{PaintHelpers.format_number(rem)}#{@unit}", muted: true)
        end

        HoverPopover.paint_on_canvas(
          canvas,
          bx, pad_t + 6.0,
          plot_l, pad_t, plot_r, h - 6.0,
          title: bar.label,
          accent: accent,
          palette: @palette,
          sans: @sans,
          bold: @family,
          mono: @mono,
          subtitle: age,
          rows: rows,
          footer: @on_select ? "Click bar to inspect" : nil,
          min_width: 178.0,
          max_width: 245.0,
        )
      end
    end

    private def draw_axes(canvas, w, h, shadow, pad_t, ph, visible, max_v, steps) : Nil
      # Inset Y-axis labels tucked right below each horizontal gridline
      unless visible.empty?
        (1..steps).each do |i|
          frac = i.to_f64 / steps.to_f64
          y = pad_t + ph * (1.0 - frac)
          label = "#{PaintHelpers.format_number(max_v * frac)}#{@unit}"
          PaintHelpers.paint_text_shadowed(canvas, label, 12.0, y + 3.0, 88.0, @mono, 9.5_f32, @palette.muted, shadow)
        end
      end

      # Inset rolling window X-axis labels along the bottom edge
      if w_ms = @window_ms
        if w_ms > 0
          axis_y = h - 19.0
          PaintHelpers.paint_text_shadowed(canvas, "-#{PaintHelpers.format_window_ms(w_ms)}", 12.0, axis_y, 64.0, @mono, 9.0_f32, @palette.muted, shadow)
          PaintHelpers.paint_text_centered_shadowed(canvas, "-#{PaintHelpers.format_window_ms(w_ms // 2)}", w * 0.5, axis_y, @mono, 9.0_f32, @palette.muted, shadow)
          PaintHelpers.paint_text_right_shadowed(canvas, "now", w - 12.0, axis_y, @mono, 9.0_f32, @palette.cyan, shadow)
        end
      end
    end

    private def draw_summary(canvas, w, shadow, visible) : Nil
      # Layer 6: Inset shadowed header, legend, percentile readout, and axis labels
      tw = PaintHelpers.paint_text_shadowed(canvas, @title, 14.0, 12.0, w * 0.45, @family, 12.5_f32, @palette.text, shadow)

      # Right-aligned legend matching TimeSeriesChart
      lx = w - 14.0
      @categories.reverse_each do |cat|
        lw = PaintHelpers.paint_text_right_shadowed(canvas, cat.name, lx, 13.0, @mono, 10.0_f32, @palette.text, shadow)
        lx -= lw + 10.0
        PaintHelpers.fill_circle(canvas, lx + 3.5, 18.5, 3.5, cat.color)
        lx -= 12.0
      end

      # Inline percentile readout tucked next to title when space permits
      unless visible.empty?
        totals = visible.map(&.total).sort!
        p50 = totals[totals.size // 2]
        p95 = totals[((totals.size - 1) * 0.95).round.to_i]
        full_stat = "#{visible.size} cycles · p50 #{PaintHelpers.format_number(p50)}#{@unit} · p95 #{PaintHelpers.format_number(p95)}#{@unit} · max #{PaintHelpers.format_number(totals.last)}#{@unit}"
        short_stat = "p50 #{PaintHelpers.format_number(p50)}#{@unit} · p95 #{PaintHelpers.format_number(p95)}#{@unit} · max #{PaintHelpers.format_number(totals.last)}#{@unit}"
        sub_x = 14.0 + tw.to_f64 + 10.0
        avail = lx - sub_x - 8.0
        stat_text = if PaintHelpers.measure_width(full_stat, @mono, 10.0_f32) <= avail
                      full_stat
                    elsif PaintHelpers.measure_width(short_stat, @mono, 10.0_f32) <= avail
                      short_stat
                    end
        if stat_text
          PaintHelpers.paint_text_shadowed(canvas, stat_text, sub_x, 13.5, avail, @mono, 10.0_f32, @palette.muted, shadow)
        end
      end
    end

    private def draw_bars(canvas, width, height, plot_l, plot_r, pad_t, base_y, ph, visible, use_time_x, max_v, steps, slot, hovered_idx) : Nil
      # Layers 2-3: Full-bleed horizontal gridlines & vertical-gradient stacked bars
      # (optionally progressively blurred along the left Y-axis edge).
      draw_plot_layers = ->(c : Graphics::Recorder) do
        (1..steps).each do |i|
          frac = i.to_f64 / steps.to_f64
          y = pad_t + ph * (1.0 - frac)
          PaintHelpers.grid_h_line(c, plot_l, plot_r, y, @palette.grid)
        end

        @painted_bars.each_with_index do |(cx, bw, bar), idx|
          x = (cx - bw * 0.5).clamp(plot_l, plot_r - bw)
          hl_w = use_time_x ? bw + 6.0 : slot
          hl_x = use_time_x ? (cx - hl_w * 0.5).clamp(plot_l, plot_r - hl_w) : (plot_l + idx.to_f64 * slot)
          selected = (@selected_label == bar.label)
          if selected
            PaintHelpers.fill_rect(c, hl_x, pad_t, hl_w, ph, @palette.cyan.with_alpha(0.18_f32))
            PaintHelpers.fill_rect(c, hl_x, pad_t, hl_w, 2.0, @palette.cyan)
          elsif hovered_idx == idx
            PaintHelpers.fill_rect(c, hl_x, pad_t, hl_w, ph, @palette.crosshair.with_alpha(0.14_f32))
          end

          y_cursor = base_y
          known = 0.0
          bar.segments.each_with_index do |val, segment_index|
            next if val <= 0.0
            known += val
            col = @categories[segment_index]?.try(&.color) || @palette.muted
            sh = {(val / max_v) * ph, 1.2}.max
            y_cursor -= sh
            paint_bar_segment(c, x, y_cursor, bw, sh, col)
          end

          rem = (bar.total - known).clamp(0.0..)
          if rem > 0.001
            sh = {(rem / max_v) * ph, 1.2}.max
            y_cursor -= sh
            paint_bar_segment(c, x, y_cursor, bw, sh, @palette.muted.with_alpha(0.55_f32))
          end
        end
      end

      if (blur = @backdrop_blur) && !visible.empty?
        card_mesh = PaintHelpers.card_mesh(width, height, radius: 10_f32)
        canvas.progressive_blur(blur, width, height, mesh: card_mesh) do
          draw_plot_layers.call(canvas)
        end
      else
        draw_plot_layers.call(canvas)
      end
    end

    private def hovered_bar_index(plot_l, plot_r, visible, use_time_x, slot)
      hovered_idx : Int32? = nil
      if hx = @hover_x
        if !visible.empty? && hx >= plot_l && hx <= plot_r
          best_d = use_time_x ? 18.0 : slot
          @painted_bars.each_with_index do |(cx, _bw, _bar), idx|
            d = (hx.to_f64 - cx).abs
            if d < best_d
              best_d = d
              hovered_idx = idx
            end
          end
        end
      end
      hovered_idx
    end

    private def layout_bars(plot_l, pw)
      @painted_bars.clear
      visible = visible_bars
      win_ms = @window_ms || 0_i64
      use_time_x = !!(win_ms > 0 && visible.any? { |b| b.timestamp_ms > 0 })
      end_ts = use_time_x ? (@anchor_ts_ms || visible.last.timestamp_ms) : 0_i64
      start_ts = use_time_x ? (end_ts - win_ms) : 0_i64

      max_v = visible.empty? ? 1.0 : PaintHelpers.nice_ceiling({visible.max_of(&.total) * 1.15, 0.5}.max)
      steps = 4

      slot = pw / {visible.size, 1}.max.to_f64
      bar_w = use_time_x ? (pw / {visible.size * 1.5, 48.0}.max).clamp(3.0, 12.0) : (slot * 0.72).clamp(2.5, 20.0)

      visible.each_with_index do |bar, idx|
        cx = if use_time_x && bar.timestamp_ms > 0
               frac_x = ((bar.timestamp_ms - start_ts).to_f64 / win_ms.to_f64).clamp(0.0, 1.0)
               plot_l + frac_x * pw
             else
               plot_l + (idx.to_f64 + 0.5) * slot
             end
        @painted_bars << {cx, bar_w, bar}
      end
      {visible, use_time_x, end_ts, max_v, steps, slot}
    end

    private def paint_bar_segment(canvas : Graphics::Recorder, x : Float64, y : Float64, bw : Float64, sh : Float64, color : Garnet::Color) : Nil
      if sh >= 3.0
        grad = Graphics::LinearGradient.new(
          0_f32, 0_f32, 0_f32, 1_f32,
          [
            Graphics::GradientStop.new(0.0_f32, color.with_alpha((color.alpha * 0.96_f32).clamp(0_f32, 1_f32))),
            Graphics::GradientStop.new(1.0_f32, color.with_alpha((color.alpha * 0.68_f32).clamp(0_f32, 1_f32))),
          ]
        )
        PaintHelpers.fill_rect_gradient(canvas, x, y, bw, sh, grad)
      else
        PaintHelpers.fill_rect(canvas, x, y, bw, sh, color)
      end
    end
  end
end
