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

  # Stacked vertical bar chart (e.g. GC Stop-The-World pause phase waterfall,
  # frame timing breakdown) with percentile summary and hover breakdown readout.
  class StackedBarChart
    getter entity : Entity
    property title : String
    property unit : String
    property empty_message : String
    getter palette : Palette

    @family : Text::FontFamily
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
      mono : Text::FontFamily? = nil,
      @unit : String = " ms",
      @empty_message : String = "No events recorded yet.",
      @palette : Palette = Palette.dark,
      height : Float32 = 220_f32,
      test_id : String? = nil,
    )
      @mono = mono || @family
      @entity = Widgets.panel(Style.new(
        layout: L::Style.new(grow: 1_f32, min_width: 240_f32, height: L::Length.points(height), shrink: 0_f32),
        clip: true
      ))
      @entity << Interactive.new
      @entity << Semantics.new(:image, @title, test_id: test_id)
      @entity << ContentPaint.new { |canvas, w, h| paint(canvas, w, h) }

      state = @entity[Interactive].state
      state.on(:pointer_move) do |ev|
        nx = ev.local_position.try(&.[0])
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
      state.on(:click) do |ev|
        if (cb = @on_select) && (pt = ev.local_position)
          if bar = bar_at(pt[0].to_f64)
            selected = bar
            ev.defer { cb.call(selected); nil }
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
      return nil if visible.empty? || @last_width <= 80.0
      pad_l = 60.0
      pad_r = 18.0
      pw = {@last_width - pad_l - pad_r, 10.0}.max
      return nil unless lx >= pad_l && lx <= pad_l + pw
      slot = pw / visible.size.to_f64
      idx = ((lx - pad_l) / slot).floor.to_i.clamp(0, visible.size - 1)
      visible[idx]
    end

    def palette=(@palette : Palette) : Nil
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

      PaintHelpers.paint_card(canvas, width, height, @palette)
      PaintHelpers.paint_text(canvas, @title, 16.0, 14.0, w * 0.55, @family, 12.5_f32, @palette.text)

      # Legend top-right
      lx = w - 16.0
      @categories.reverse_each do |cat|
        lw = PaintHelpers.paint_text_right(canvas, cat.name, lx, 15.0, @family, 10.0_f32, @palette.muted)
        lx -= lw + 10.0
        PaintHelpers.fill_circle(canvas, lx + 3.5, 20.5, 3.5, cat.color)
        lx -= 12.0
      end

      pad_l = 60.0
      pad_r = 18.0
      pad_t = 44.0
      pad_b = @window_ms ? 36.0 : 28.0
      pw = {w - pad_l - pad_r, 10.0}.max
      ph = {h - pad_t - pad_b, 10.0}.max

      @painted_bars.clear
      visible = visible_bars
      if visible.empty?
        if win_ms = @window_ms
          if win_ms > 0
            axis_y = pad_t + ph + 4.0
            PaintHelpers.paint_text(canvas, "-#{PaintHelpers.format_window_ms(win_ms)}", pad_l, axis_y, 64.0, @mono, 9.0_f32, @palette.muted)
            PaintHelpers.paint_text_centered(canvas, "-#{PaintHelpers.format_window_ms(win_ms // 2)}", pad_l + pw * 0.5, axis_y, @mono, 9.0_f32, @palette.muted)
            PaintHelpers.paint_text_right(canvas, "now", pad_l + pw, axis_y, @mono, 9.0_f32, @palette.cyan)
          end
        end
        PaintHelpers.paint_text(canvas, @empty_message, pad_l, pad_t + ph * 0.45, pw, @family, 11.0_f32, @palette.muted)
        return
      end

      max_v = visible.max_of(&.total)
      max_v = PaintHelpers.nice_ceiling({max_v * 1.15, 0.5}.max)

      # Gridlines
      (1..4).each do |i|
        frac = i.to_f64 / 4.0
        y = pad_t + ph * (1.0 - frac)
        PaintHelpers.grid_h_line(canvas, pad_l, pad_l + pw, y, @palette.grid)
        PaintHelpers.paint_text_right(canvas, "#{PaintHelpers.format_number(max_v * frac)}#{@unit}", pad_l - 8.0, y - 6.0, @mono, 9.5_f32, @palette.muted)
      end
      PaintHelpers.grid_h_line(canvas, pad_l, pad_l + pw, pad_t + ph, @palette.border)

      win_ms = @window_ms
      use_time_x = !!(win_ms && win_ms > 0 && visible.any? { |b| b.timestamp_ms > 0 })
      end_ts = use_time_x ? (@anchor_ts_ms || visible.last.timestamp_ms) : 0_i64
      start_ts = use_time_x ? (end_ts - win_ms.not_nil!) : 0_i64

      if use_time_x && win_ms
        axis_y = pad_t + ph + 4.0
        PaintHelpers.paint_text(canvas, "-#{PaintHelpers.format_window_ms(win_ms)}", pad_l, axis_y, 64.0, @mono, 9.0_f32, @palette.muted)
        PaintHelpers.paint_text_centered(canvas, "-#{PaintHelpers.format_window_ms(win_ms // 2)}", pad_l + pw * 0.5, axis_y, @mono, 9.0_f32, @palette.muted)
        PaintHelpers.paint_text_right(canvas, "now", pad_l + pw, axis_y, @mono, 9.0_f32, @palette.cyan)
      end

      slot = pw / {visible.size, 1}.max.to_f64
      bar_w = use_time_x ? (pw / {visible.size * 1.5, 48.0}.max).clamp(3.0, 12.0) : (slot * 0.72).clamp(2.5, 20.0)

      # Compute bar positions
      visible.each_with_index do |bar, idx|
        cx = if use_time_x && bar.timestamp_ms > 0
               frac_x = ((bar.timestamp_ms - start_ts).to_f64 / win_ms.not_nil!.to_f64).clamp(0.0, 1.0)
               pad_l + frac_x * pw
             else
               pad_l + (idx.to_f64 + 0.5) * slot
             end
        @painted_bars << {cx, bar_w, bar}
      end

      hovered_idx : Int32? = nil
      if hx = @hover_x
        if hx >= pad_l && hx <= pad_l + pw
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

      @painted_bars.each_with_index do |(cx, bw, bar), idx|
        x = (cx - bw * 0.5).clamp(pad_l, pad_l + pw - bw)
        hl_w = use_time_x ? bw + 6.0 : slot
        hl_x = use_time_x ? (cx - hl_w * 0.5).clamp(pad_l, pad_l + pw - hl_w) : (pad_l + idx.to_f64 * slot)
        selected = (@selected_label == bar.label)
        if selected
          PaintHelpers.fill_rect(canvas, hl_x, pad_t, hl_w, ph, @palette.cyan.with_alpha(0.18_f32))
          PaintHelpers.fill_rect(canvas, hl_x, pad_t, hl_w, 2.0, @palette.cyan)
        elsif hovered_idx == idx
          PaintHelpers.fill_rect(canvas, hl_x, pad_t, hl_w, ph, @palette.crosshair.with_alpha(0.14_f32))
        end

        y_cursor = pad_t + ph
        known = 0.0
        bar.segments.each_with_index do |val, si|
          next if val <= 0.0
          known += val
          col = @categories[si]?.try(&.color) || @palette.muted
          sh = (val / max_v) * ph
          y_cursor -= sh
          PaintHelpers.fill_rect(canvas, x, y_cursor, bw, {sh, 1.2}.max, col)
        end

        rem = (bar.total - known).clamp(0.0..)
        if rem > 0.001
          sh = (rem / max_v) * ph
          y_cursor -= sh
          PaintHelpers.fill_rect(canvas, x, y_cursor, bw, {sh, 1.2}.max, @palette.muted.with_alpha(0.55_f32))
        end
      end

      # Footer percentiles
      totals = visible.map(&.total).sort!
      p50 = totals[totals.size // 2]
      p95 = totals[((totals.size - 1) * 0.95).round.to_i]
      footer = "Cycles: #{visible.size}   |   p50: #{PaintHelpers.format_number(p50)}#{@unit}   |   p95: #{PaintHelpers.format_number(p95)}#{@unit}   |   max: #{PaintHelpers.format_number(totals.last)}#{@unit}"
      PaintHelpers.paint_text(canvas, footer, pad_l, h - 16.0, pw, @mono, 9.5_f32, @palette.muted)

      # Hover tooltip
      if hi = hovered_idx
        bx, _bw, bar = @painted_bars[hi]
        lines = [{"#{bar.label} — #{PaintHelpers.format_number(bar.total)}#{@unit}", @palette.text}]
        if use_time_x && bar.timestamp_ms > 0
          rel_ms = {end_ts - bar.timestamp_ms, 0_i64}.max
          age = rel_ms < 500 ? "now" : "-#{PaintHelpers.format_window_ms(rel_ms)}"
          lines << {age, @palette.muted}
        end
        bar.segments.each_with_index do |val, si|
          next if val <= 0.0
          if cat = @categories[si]?
            lines << {"#{cat.name}: #{PaintHelpers.format_number(val)}#{@unit}", cat.color}
          end
        end
        lines << {"Click bar to inspect", @palette.muted} if @on_select
        tip_w = 172.0
        tip_h = 10.0 + lines.size * 15.0
        tx = bx + 10.0 + tip_w > pad_l + pw ? (bx - tip_w - 10.0) : (bx + 10.0)
        ty = pad_t + 6.0
        PaintHelpers.fill_rect(canvas, tx, ty, tip_w, tip_h, @palette.tooltip_bg)
        PaintHelpers.stroke_rect(canvas, tx, ty, tip_w, tip_h, @palette.border, 1.0)
        lines.each_with_index do |(txt, col), li|
          PaintHelpers.paint_text(canvas, txt, tx + 7.0, ty + 5.0 + li * 15.0, tip_w - 14.0, @mono, 10.0_f32, col)
        end
      end
    end
  end
end
