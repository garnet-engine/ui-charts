module Garnet::UI::Charts
  # One time-slice column of bucket counts in a `HeatmapChart`.
  struct HeatmapColumn
    getter timestamp_ms : Int64
    getter counts : Array(UInt64)
    getter summary : String?

    def initialize(@timestamp_ms : Int64, @counts : Array(UInt64), @summary : String? = nil)
    end
  end

  # Interactive 2D time-bucketed heatmap chart matching `TimeSeriesChart`'s card surface,
  # inset shadowed header/legend, optional left-edge progressive blur & gradient fade behind
  # Y-axis bucket labels, rolling time-window X-axis projection, and structured `HoverPopover`.
  class HeatmapChart
    getter entity : Entity
    property title : String
    property subtitle : String
    property right_label : String
    property unit : String
    property accent : Garnet::Color
    getter palette : Palette
    getter backdrop_fade : GradientFade?
    getter backdrop_blur : Graphics::BackdropBlur?
    property on_range_select : Proc(Int64, Int64, Nil)? = nil
    property on_drag_change : Proc(Bool, Nil)? = nil

    @family : Text::FontFamily
    @sans : Text::FontFamily
    @mono : Text::FontFamily
    @columns = [] of HeatmapColumn
    @bucket_bounds = [] of Float64
    @window_ms : Int64? = nil
    @window_end_ms : Int64? = nil
    @end_label : String = "now"
    @hover_pos : Tuple(Float32, Float32)? = nil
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
      @subtitle : String = "",
      @right_label : String = "",
      accent : Garnet::Color? = nil,
      @palette : Palette = Palette.dark,
      @backdrop_fade : GradientFade? = TimeSeriesChart::DEFAULT_AXIS_FADE,
      @backdrop_blur : Graphics::BackdropBlur? = TimeSeriesChart::DEFAULT_AXIS_BLUR,
      @on_range_select : Proc(Int64, Int64, Nil)? = nil,
      @on_drag_change : Proc(Bool, Nil)? = nil,
      height : Float32 = 190_f32,
      test_id : String? = nil,
    )
      @sans = sans || @family
      @mono = mono || @family
      @accent = accent || @palette.cyan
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
      columns : Array(HeatmapColumn),
      bucket_bounds : Array(Float64) = [] of Float64,
      *,
      subtitle : String = @subtitle,
      right_label : String = @right_label,
      window_ms : Int64? = nil,
      window_end_ms : Int64? = nil,
      end_label : String = "now",
    ) : Nil
      @columns = if columns.size <= 240
                   columns.dup
                 else
                   stride = (columns.size / 240.0).ceil.to_i
                   out = Array(HeatmapColumn).new(242)
                   columns.each_with_index do |column, idx|
                     out << column if idx % stride == 0 || idx == columns.size - 1
                   end
                   out
                 end
      @bucket_bounds = bucket_bounds.dup
      @subtitle = subtitle
      @right_label = right_label
      @window_ms = window_ms
      @window_end_ms = window_end_ms
      @end_label = end_label
      @revision &+= 1
    end

    private def wire_hover : Nil
      state = @entity[Interactive].state
      state.on(:pointer_down) do |event|
        next unless @on_range_select
        win_ms, use_time_x, _, _ = time_window(@columns)
        next unless use_time_x && win_ms > 0
        if pt = event.local_position
          w = @last_width > 24_f32 ? @last_width : 240_f32
          plot_l = 2_f32
          plot_r = {w - 2_f32, plot_l + 10_f32}.max
          cx = pt[0].clamp(plot_l, plot_r)
          @dragging = true
          @drag_start_x = cx
          @drag_current_x = cx
          @on_drag_change.try &.call(true)
          @revision &+= 1
        end
      end
      state.on(:pointer_move) do |event|
        if pt = event.local_position
          if @dragging && @on_range_select
            w = @last_width > 24_f32 ? @last_width : 240_f32
            plot_l = 2_f32
            plot_r = {w - 2_f32, plot_l + 10_f32}.max
            cx = pt[0].clamp(plot_l, plot_r)
            if @drag_current_x != cx
              @drag_current_x = cx
              @revision &+= 1
            end
          else
            pos = {pt[0], pt[1]}
            if @hover_pos != pos
              @hover_pos = pos
              @revision &+= 1
            end
          end
        end
      end
      state.on(:pointer_up) do |event|
        next unless @dragging
        @dragging = false
        sx = @drag_start_x
        ex = if pt = event.local_position
               w = @last_width > 24_f32 ? @last_width : 240_f32
               pt[0].clamp(2_f32, {w - 2_f32, 12_f32}.max)
             else
               @drag_current_x
             end
        @drag_start_x = nil
        @drag_current_x = nil
        @on_drag_change.try &.call(false)
        @revision &+= 1

        if (cb = @on_range_select) && sx && ex && (ex - sx).abs >= 6_f32 && @last_width > 24_f32
          win_ms, use_time_x, start_ts, end_ts = time_window(@columns)
          if use_time_x && win_ms > 0
            plot_l = 2.0
            pw = {@last_width.to_f64 - 4.0, 10.0}.max
            x0, x1 = sx <= ex ? {sx, ex} : {ex, sx}
            t0 = TimeSeriesChart.unproject_x(x0, start_ts, win_ms, plot_l, pw)
            t1 = TimeSeriesChart.unproject_x(x1, start_ts, win_ms, plot_l, pw)
            t1 = {t1, end_ts}.min
            if t1 > t0
              event.defer { cb.call(t0, t1) }
            end
          end
        end
      end
      state.on(:pointer_cancel) do |_event|
        if @dragging
          @dragging = false
          @drag_start_x = nil
          @drag_current_x = nil
          @on_drag_change.try &.call(false)
          @revision &+= 1
        end
      end
      state.on(:hover_leave) do |_event|
        if @hover_pos
          @hover_pos = nil
          @revision &+= 1
        end
      end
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

      # Edge-to-edge plot geometry matching TimeSeriesChart
      plot_l = 2.0
      plot_r = w - 2.0
      pad_t = 38.0
      zero_y = h - 22.0
      pw = {plot_r - plot_l, 10.0}.max
      ph = {zero_y - pad_t, 10.0}.max

      cols = @columns
      bounds = @bucket_bounds
      num_buckets = cols.max_of?(&.counts.size) || (bounds.size + 1)
      num_buckets = {num_buckets, 1}.max
      max_cnt = peak_count(cols)

      win_ms, use_time_x, start_ts, end_ts = time_window(cols)

      col_w = column_width(pw, cols, win_ms, use_time_x)

      row_h = ph / num_buckets.to_f64
      step_lbl = {num_buckets // 4, 1}.max

      hovered = draw_cells(canvas, width, height, plot_l, plot_r, pad_t, pw, ph, cols, num_buckets, max_cnt, win_ms, use_time_x, start_ts, col_w, row_h, step_lbl)

      # Layer 5: Optional left-edge gradient fade scrim behind Y-axis bucket labels
      if (fade = @backdrop_fade) && !cols.empty?
        scrim_grad = fade.to_gradient(w, @palette.surface)
        PaintHelpers.fill_card_gradient(canvas, width, height, scrim_grad, radius: 10_f32)
      end

      # Layer 6: Crisp rounded card border
      PaintHelpers.paint_card_border(canvas, width, height, @palette.border, radius: 10_f32)

      draw_labels(canvas, w, h, shadow, pad_t, ph, bounds, num_buckets, row_h, step_lbl)

      if cols.empty?
        PaintHelpers.paint_text_centered_shadowed(canvas, "Waiting for samples…", w * 0.5, pad_t + ph * 0.44, @family, 11.0_f32, @palette.muted, shadow)
        return
      end

      if @dragging && (sx = @drag_start_x) && (ex = @drag_current_x) && (ex - sx).abs >= 3_f32
        draw_range_selection(canvas, shadow, sx, ex, plot_l, pw, pad_t, ph, win_ms, use_time_x, start_ts)
      else
        draw_cell_tip(canvas, h, plot_l, plot_r, pad_t, bounds, use_time_x, end_ts, hovered)
      end
    end

    private def draw_range_selection(canvas, shadow, sx : Float32, ex : Float32, plot_l : Float64, pw : Float64, pad_t : Float64, ph : Float64, win_ms : Int64, use_time_x : Bool, start_ts : Int64) : Nil
      x0, x1 = sx <= ex ? {sx.to_f64, ex.to_f64} : {ex.to_f64, sx.to_f64}
      sel_w = x1 - x0
      return if sel_w < 2.0
      PaintHelpers.fill_rect(canvas, x0, pad_t, sel_w, ph, @accent.with_alpha(0.18_f32))
      PaintHelpers.fill_rect(canvas, x0, pad_t, 1.5, ph, @accent.with_alpha(0.85_f32))
      PaintHelpers.fill_rect(canvas, x1 - 1.5, pad_t, 1.5, ph, @accent.with_alpha(0.85_f32))
      if use_time_x && win_ms > 0 && sel_w >= 28.0
        t0 = TimeSeriesChart.unproject_x(x0.to_f32, start_ts, win_ms, plot_l, pw)
        t1 = TimeSeriesChart.unproject_x(x1.to_f32, start_ts, win_ms, plot_l, pw)
        span_lbl = PaintHelpers.format_window_ms({t1 - t0, 1_i64}.max)
        PaintHelpers.paint_text_centered_shadowed(canvas, span_lbl, x0 + sel_w * 0.5, pad_t + 8.0, @mono, 10.0_f32, @palette.text, shadow)
      end
    end

    private def draw_cell_tip(canvas, h, plot_l, plot_r, pad_t, bounds, use_time_x, end_ts, hovered) : Nil
      # Layer 7: Interactive hover cell highlight + structured HoverPopover readout
      if hov = hovered
        hcol, bi, cnt, bx, by, bw, bh = hov
        PaintHelpers.stroke_rect(canvas, bx, by, bw, bh, @palette.text, 1.2)
        lo_s = bi == 0 ? "0" : (bi - 1 < bounds.size ? PaintHelpers.format_number(bounds[bi - 1]) : "?")
        hi_s = bi < bounds.size ? "#{PaintHelpers.format_number(bounds[bi])}#{@unit}" : "+Inf"
        age_line = if use_time_x
                     rel_ms = {end_ts - hcol.timestamp_ms, 0_i64}.max
                     rel_ms < 500 ? @end_label : "-#{PaintHelpers.format_window_ms(rel_ms)}"
                   end
        rows = [
          HoverRow.new(@accent, "Bucket", "[#{lo_s}..#{hi_s}]"),
          HoverRow.new(@palette.text, "Count", cnt.to_s),
        ]
        if extra = hcol.summary
          rows << HoverRow.new(@palette.muted, "Mean", extra)
        end

        HoverPopover.paint_on_canvas(
          canvas,
          bx + bw * 0.5, by,
          plot_l, pad_t, plot_r, h - 6.0,
          title: @title,
          accent: @accent,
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

    private def draw_labels(canvas, w, h, shadow, pad_t, ph, bounds, num_buckets, row_h, step_lbl) : Nil
      # Header: Left title + optional subtitle
      tw = PaintHelpers.paint_text_shadowed(canvas, @title, 14.0, 12.0, w * 0.55, @family, 12.5_f32, @palette.text, shadow)
      unless @subtitle.empty?
        PaintHelpers.paint_text_shadowed(canvas, @subtitle, 14.0 + tw + 10.0, 13.5, w * 0.3, @mono, 10.0_f32, @palette.muted, shadow)
      end

      # Header: Right-aligned legend label with accent dot
      unless @right_label.empty?
        lx = w - 14.0
        lw = PaintHelpers.paint_text_right_shadowed(canvas, @right_label, lx, 13.0, @mono, 10.0_f32, @palette.text, shadow)
        lx -= lw + 10.0
        PaintHelpers.fill_circle(canvas, lx + 3.5, 18.5, 3.5, @accent)
      end

      # Inset Y-axis bucket boundary labels tucked along left edge
      num_buckets.times do |bucket_index|
        next unless bucket_index % step_lbl == 0
        y = pad_t + ph - (bucket_index + 1) * row_h
        lbl = format_bound(bucket_index, bounds)
        PaintHelpers.paint_text_shadowed(canvas, lbl, 12.0, y + {row_h * 0.15, 2.0}.max, 88.0, @mono, 9.5_f32, @palette.muted, shadow)
      end

      # Rolling window X-axis labels along the bottom edge
      if w_ms = @window_ms
        if w_ms > 0
          axis_y = h - 19.0
          PaintHelpers.paint_text_shadowed(canvas, "-#{PaintHelpers.format_window_ms(w_ms)}", 12.0, axis_y, 64.0, @mono, 9.0_f32, @palette.muted, shadow)
          PaintHelpers.paint_text_centered_shadowed(canvas, "-#{PaintHelpers.format_window_ms(w_ms // 2)}", w * 0.5, axis_y, @mono, 9.0_f32, @palette.muted, shadow)
          PaintHelpers.paint_text_right_shadowed(canvas, @end_label, w - 12.0, axis_y, @mono, 9.0_f32, @palette.cyan, shadow)
        end
      end
    end

    private def draw_cells(canvas, width, height, plot_l, plot_r, pad_t, pw, ph, cols, num_buckets, max_cnt, win_ms, use_time_x, start_ts, col_w, row_h, step_lbl)
      # Track hovered cell during plot geometry pass
      hovered : Tuple(HeatmapColumn, Int32, UInt64, Float64, Float64, Float64, Float64)? = nil
      hpos = @hover_pos

      draw_plot_layers = ->(c : Graphics::Recorder) do
        num_buckets.times do |bucket_index|
          next unless bucket_index % step_lbl == 0
          y = pad_t + ph - bucket_index * row_h
          PaintHelpers.grid_h_line(c, plot_l, plot_r, y, @palette.grid)
        end
        PaintHelpers.grid_h_line(c, plot_l, plot_r, pad_t, @palette.grid)

        unless cols.empty?
          cols.each_with_index do |col, column_index|
            cx = if use_time_x
                   px = TimeSeriesChart.project_x(col.timestamp_ms, start_ts, win_ms, plot_l, pw).to_f64
                   px - col_w * 0.5
                 else
                   plot_l + column_index.to_f64 * (pw / cols.size.to_f64)
                 end
            draw_l = {cx + 0.5, plot_l}.max
            draw_r = {cx + col_w - 0.5, plot_r}.min
            draw_w = draw_r - draw_l
            next if draw_w <= 0.5

            col.counts.each_with_index do |cnt, bucket_index|
              next if bucket_index >= num_buckets
              cy = pad_t + ph - (bucket_index + 1) * row_h
              draw_h = {row_h - 1.0, 1.0}.max
              if cnt > 0
                ratio = (cnt.to_f64 / max_cnt.to_f64).clamp(0.0, 1.0)
                alpha = (0.16 + 0.80 * (ratio ** 0.42)).clamp(0.16, 0.96).to_f32
                PaintHelpers.fill_rounded_rect(c, draw_l, cy + 0.5, draw_w, draw_h, @accent.with_alpha(alpha), 1.5_f32)
              end

              if cell_hit?(hpos, draw_l, draw_r, cy, row_h)
                hovered = {col, bucket_index, cnt, draw_l, cy, draw_w, row_h}
              end
            end
          end
        end
      end

      if (blur = @backdrop_blur) && !cols.empty?
        card_mesh = PaintHelpers.card_mesh(width, height, radius: 10_f32)
        canvas.progressive_blur(blur, width, height, mesh: card_mesh) do
          draw_plot_layers.call(canvas)
        end
      else
        draw_plot_layers.call(canvas)
      end
      hovered
    end

    private def cell_hit?(hpos, draw_l, draw_r, cy, row_h) : Bool
      return false unless hp = hpos
      hx, hy = hp[0].to_f64, hp[1].to_f64
      hx >= draw_l && hx <= draw_r && hy >= cy && hy <= cy + row_h
    end

    private def peak_count(cols)
      max_cnt = 1_u64
      cols.each do |col|
        col.counts.each { |count| max_cnt = count if count > max_cnt }
      end
      max_cnt
    end

    private def column_width(pw, cols, win_ms, use_time_x) : Float64
      if cols.empty?
        10.0
      elsif use_time_x && cols.size >= 2
        gaps = [] of Float64
        (1...cols.size).each do |i|
          dt = (cols[i].timestamp_ms - cols[i - 1].timestamp_ms).to_f64
          gaps << dt if dt > 0.0
        end
        if gaps.empty?
          10.0
        else
          gaps.sort!
          med_dt = gaps[gaps.size // 2]
          ((med_dt / win_ms.to_f64) * pw).clamp(4.0, 26.0)
        end
      elsif use_time_x
        12.0
      else
        (pw / cols.size.to_f64).clamp(4.0, 28.0)
      end
    end

    private def time_window(cols)
      win_ms = @window_ms || 0_i64
      use_time_x = !!(win_ms > 0 && !cols.empty? && (cols.last.timestamp_ms > 0 || (@window_end_ms || 0_i64) > 0))
      end_ts = if use_time_x
                 if w_end = @window_end_ms
                   w_end > 0 ? w_end : cols.last.timestamp_ms
                 else
                   cols.last.timestamp_ms
                 end
               else
                 0_i64
               end
      start_ts = use_time_x ? (end_ts - win_ms) : 0_i64
      {win_ms, use_time_x, start_ts, end_ts}
    end

    private def format_bound(bi : Int32, bounds : Array(Float64)) : String
      if bi < bounds.size
        "#{PaintHelpers.format_number(bounds[bi])}#{@unit}"
      else
        "+Inf"
      end
    end
  end
end
