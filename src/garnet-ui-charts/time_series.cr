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

    @family : Text::FontFamily
    @sans : Text::FontFamily
    @mono : Text::FontFamily
    @series = [] of Series
    @timestamps_ms : Array(Int64)? = nil
    @window_ms : Int64? = nil
    @hover_x : Float32? = nil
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
      @entity << Semantics.new(:image, @title, test_id: test_id)
      @entity << ContentPaint.new { |canvas, w, h| paint(canvas, w, h) }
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

    def update(series : Array(Series), subtitle : String = @subtitle, *, timestamps_ms : Array(Int64)? = nil, window_ms : Int64? = nil) : Nil
      @series = series.map { |s| Series.new(s.name, s.color, PaintHelpers.downsample(s.values, 140), s.fill?) }
      @timestamps_ms = timestamps_ms ? PaintHelpers.downsample_i64(timestamps_ms, 140) : nil
      @window_ms = window_ms
      @subtitle = subtitle
      @revision &+= 1
    end

    private def wire_hover : Nil
      state = @entity[Interactive].state
      state.on(:pointer_move) do |event|
        if pt = event.local_position
          if @hover_x != pt[0]
            @hover_x = pt[0]
            @revision &+= 1
          end
        end
      end
      state.on(:hover_leave) do |_event|
        if @hover_x
          @hover_x = nil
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

      # Compute Y ceiling
      max_v = @min_ceiling
      max_n = 0
      @series.each do |s|
        max_n = s.values.size if s.values.size > max_n
        s.values.each { |v| max_v = v if v.finite? && v > max_v }
      end
      max_v = PaintHelpers.nice_ceiling(max_v * 1.12)

      # Layer 2-4: Horizontal gridlines, layered vertical alpha-gradient fills, and crisp polylines
      # (optionally progressively blurred along the left Y-axis edge).
      steps = 4
      ts = @timestamps_ms
      win_ms = @window_ms
      use_time_x = !!(ts && win_ms && win_ms > 0 && ts.size >= 2 && ts.last > 0)
      end_ts = use_time_x ? ts.not_nil!.last : 0_i64
      start_ts = use_time_x ? (end_ts - win_ms.not_nil!) : 0_i64

      draw_plot_layers = ->(c : Graphics::Recorder) do
        (1..steps).each do |i|
          frac = i.to_f64 / steps.to_f64
          y = pad_t + ph * (1.0 - frac)
          PaintHelpers.grid_h_line(c, plot_l, plot_r, y, @palette.grid)
        end

        if max_n >= 2
          filled_count = @series.count { |s| s.fill? && s.values.size >= 2 }
          top_alpha = filled_count > 2 ? 0.20_f32 : (filled_count > 1 ? 0.24_f32 : 0.30_f32)
          mid_alpha = filled_count > 2 ? 0.06_f32 : (filled_count > 1 ? 0.08_f32 : 0.10_f32)

          plotted = Array(Tuple(Series, Array(Float32), Array(Float32), Float32)).new(@series.size)
          @series.each do |s|
            vals = s.values
            next if vals.size < 2
            n = vals.size
            step_x = pw / (n - 1).to_f64
            xs = Array(Float32).new(n)
            ys = Array(Float32).new(n)
            top_y = base_y
            vals.each_with_index do |v, idx|
              px = if use_time_x && ts && idx < ts.size
                     frac_x = ((ts.unsafe_fetch(idx) - start_ts).to_f64 / win_ms.not_nil!.to_f64).clamp(0.0, 1.0)
                     (plot_l + frac_x * pw).to_f32
                   else
                     (plot_l + idx.to_f64 * step_x).to_f32
                   end
              py = (pad_t + ph - (v.clamp(0.0, max_v) / max_v) * ph).to_f32
              xs << px
              ys << py
              top_y = py if py < top_y
            end
            plotted << {s, xs, ys, top_y}
          end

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

          plotted.each do |(s, xs, ys, _top_y)|
            PaintHelpers.stroke_polyline(c, xs, ys, 1.8_f32, s.color)
          end
        end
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

      # Layer 6: Inset shadowed header, legend, and axis labels
      tw = PaintHelpers.paint_text_shadowed(canvas, @title, 14.0, 12.0, w * 0.55, @family, 12.5_f32, @palette.text, shadow)
      unless @subtitle.empty?
        PaintHelpers.paint_text_shadowed(canvas, @subtitle, 14.0 + tw + 10.0, 13.5, w * 0.3, @mono, 10.0_f32, @palette.muted, shadow)
      end

      # Right-aligned live legend
      lx = w - 14.0
      @series.reverse_each do |s|
        val_str = s.values.empty? ? "—" : "#{PaintHelpers.format_number(s.values.last)}#{@unit}"
        lbl = "#{s.name} #{val_str}"
        lw = PaintHelpers.paint_text_right_shadowed(canvas, lbl, lx, 13.0, @mono, 10.0_f32, @palette.text, shadow)
        lx -= lw + 10.0
        PaintHelpers.fill_circle(canvas, lx + 3.5, 18.5, 3.5, s.color)
        lx -= 12.0
      end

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
          PaintHelpers.paint_text_right_shadowed(canvas, "now", w - 12.0, axis_y, @mono, 9.0_f32, @palette.cyan, shadow)
        end
      end

      if max_n < 2
        PaintHelpers.paint_text_centered_shadowed(canvas, "Waiting for samples…", w * 0.5, pad_t + ph * 0.44, @family, 11.0_f32, @palette.muted, shadow)
        return
      end

      # Layer 7: Interactive hover crosshair & tooltip readout
      if hx = @hover_x
        if hx >= plot_l && hx <= plot_r
          frac = ((hx.to_f64 - plot_l) / pw).clamp(0.0, 1.0)
          idx = 0
          cx = plot_l + frac * pw
          age_line : String? = nil

          if use_time_x && ts && !ts.empty?
            target_ts = start_ts + (frac * win_ms.not_nil!.to_f64).round.to_i64
            best_i = 0
            best_d = (ts[0] - target_ts).abs
            ts.each_with_index do |t, ti|
              d = (t - target_ts).abs
              if d < best_d
                best_d = d
                best_i = ti
              end
            end
            idx = best_i.clamp(0, max_n - 1)
            frac_x = ((ts[idx] - start_ts).to_f64 / win_ms.not_nil!.to_f64).clamp(0.0, 1.0)
            cx = plot_l + frac_x * pw
            rel_ms = {end_ts - ts[idx], 0_i64}.max
            age_line = rel_ms < 500 ? "now" : "-#{PaintHelpers.format_window_ms(rel_ms)}"
          else
            idx = (frac * (max_n - 1)).round.to_i.clamp(0, max_n - 1)
            cx = plot_l + (idx.to_f64 / (max_n - 1).to_f64) * pw
          end

          PaintHelpers.fill_rect(canvas, cx - 0.5, pad_t, 1.0, ph, @palette.crosshair)

          # Highlight dots & build structured HoverPopover-style readout
          rows = [] of HoverRow
          @series.each do |s|
            if idx < s.values.size
              v = s.values[idx]
              cy = pad_t + ph - (v.clamp(0.0, max_v) / max_v) * ph
              PaintHelpers.fill_circle(canvas, cx, cy, 3.5, s.color)
              rows << HoverRow.new(s.color, s.name, "#{PaintHelpers.format_number(v)}#{@unit}", line_swatch: true)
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
  end
end
