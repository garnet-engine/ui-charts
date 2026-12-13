module Garnet::UI::Charts
  # Configurable directional alpha-gradient fade scrim overlaid behind foreground
  # typography on a chart or sparkline card. Independently configurable from
  # `Graphics::BackdropBlur`.
  struct GradientFade
    getter extent : Float32
    getter min_width : Float32
    getter max_width : Float32?
    getter start_alpha : Float32
    getter mid_alpha : Float32
    getter tail_alpha : Float32
    getter end_alpha : Float32
    getter color : Garnet::Color?

    def initialize(
      *,
      @extent : Float32 = 0.74_f32,
      @min_width : Float32 = 150_f32,
      @max_width : Float32? = nil,
      @start_alpha : Float32 = 0.72_f32,
      @mid_alpha : Float32 = 0.48_f32,
      @tail_alpha : Float32 = 0.12_f32,
      @end_alpha : Float32 = 0.0_f32,
      @color : Garnet::Color? = nil,
    )
    end

    def to_gradient(width : Float64, fallback_color : Garnet::Color) : Graphics::LinearGradient
      base = @color || fallback_color
      scrim_w = {width * @extent.to_f64, @min_width.to_f64}.max
      if cap = @max_width
        scrim_w = {scrim_w, cap.to_f64}.min
      end
      scrim_w = scrim_w.clamp(1.0, width).to_f32
      Graphics::LinearGradient.new(
        0_f32, 0_f32,
        scrim_w, 0_f32,
        [
          Graphics::GradientStop.new(0.0_f32, base.with_alpha(@start_alpha)),
          Graphics::GradientStop.new(0.50_f32, base.with_alpha(@mid_alpha)),
          Graphics::GradientStop.new(0.80_f32, base.with_alpha(@tail_alpha)),
          Graphics::GradientStop.new(1.0_f32, base.with_alpha(@end_alpha)),
        ]
      )
    end
  end

  # KPI Metric Card with uppercase title, prominent accent value, subtitle, and
  # optional edge-to-edge background sparkline with independently configurable
  # progressive backdrop blur (`backdrop_blur`) and gradient fade scrim (`backdrop_fade`).
  class MetricCard
    DEFAULT_BACKDROP_FADE = GradientFade.new
    DEFAULT_BACKDROP_BLUR = Graphics::BackdropBlur.progressive(
      5.0_f32,
      0_f32, 0_f32,
      0.74_f32, 0_f32,
      start_strength: 1_f32,
      end_strength: 0_f32,
      steps: 3,
      normalized: true,
    )

    getter entity : Entity
    property title : String
    property value : String = "—"
    property subtitle : String = ""
    property accent : Garnet::Color
    getter palette : Palette
    getter backdrop_fade : GradientFade?
    getter backdrop_blur : Graphics::BackdropBlur?

    @family : Text::FontFamily
    @mono : Text::FontFamily
    @sparkline = [] of Float64
    @timestamps_ms : Array(Int64)? = nil
    @window_ms : Int64? = nil
    @revision : UInt64 = 1_u64
    @cache = PaintHelpers::DrawingCache.new

    def initialize(
      @title : String,
      @family : Text::FontFamily,
      *,
      mono : Text::FontFamily? = nil,
      @accent : Garnet::Color = Palette.dark.cyan,
      @palette : Palette = Palette.dark,
      @backdrop_fade : GradientFade? = DEFAULT_BACKDROP_FADE,
      @backdrop_blur : Graphics::BackdropBlur? = DEFAULT_BACKDROP_BLUR,
      height : Float32 = 94_f32,
      test_id : String? = nil,
    )
      @mono = mono || @family
      @entity = Widgets.panel(Style.new(
        layout: L::Style.new(grow: 1_f32, min_width: 170_f32, height: L::Length.points(height), shrink: 0_f32),
        clip: true
      ))
      @entity << Interactive.new
      @entity << Semantics.new(:status, @title, test_id: test_id)
      @entity << ContentPaint.new { |canvas, width, paint_height| paint(canvas, width, paint_height) }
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

    def update(value : String, subtitle : String = "", sparkline : Array(Float64) = @sparkline, *, timestamps_ms : Array(Int64)? = nil, window_ms : Int64? = nil) : Nil
      ds, ts = if raw_ts = timestamps_ms
                 if raw_ts.size == sparkline.size
                   PaintHelpers.downsample_with_timestamps(sparkline, raw_ts, 72)
                 else
                   {PaintHelpers.downsample(sparkline, 72), PaintHelpers.downsample_i64(raw_ts, 72)}
                 end
               else
                 {PaintHelpers.downsample(sparkline, 72), nil}
               end
      return if @value == value && @subtitle == subtitle && @sparkline == ds && @timestamps_ms == ts && @window_ms == window_ms
      @value = value
      @subtitle = subtitle
      @sparkline = ds
      @timestamps_ms = ts
      @window_ms = window_ms
      @revision &+= 1
    end

    private def paint(canvas : Graphics::Recorder, width : Float32, height : Float32) : Nil
      @cache.draw(canvas, @revision, width, height) do |rec|
        paint_uncached(rec, width, height)
      end
    end

    private def paint_sparkline_layer(canvas : Graphics::Recorder, xs : Array(Float32), ys : Array(Float32),
                                      top_y : Float32, base_y : Float64) : Nil
      area_grad = Graphics::LinearGradient.new(
        0_f32, {top_y - 4_f32, 1_f32}.max,
        0_f32, base_y.to_f32,
        [
          Graphics::GradientStop.new(0.0_f32, @accent.with_alpha(0.34_f32)),
          Graphics::GradientStop.new(0.62_f32, @accent.with_alpha(0.12_f32)),
          Graphics::GradientStop.new(0.92_f32, @accent.with_alpha(0.0_f32)),
          Graphics::GradientStop.new(1.0_f32, @accent.with_alpha(0.0_f32)),
        ]
      )
      PaintHelpers.fill_area_strip(canvas, xs, ys, base_y.to_f32, @accent, gradient: area_grad)
      PaintHelpers.stroke_polyline(canvas, xs, ys, 1.85_f32, @accent.with_alpha(0.92_f32))

      # Subtle live beacon dot at the rightmost sample
      last_x = xs.last.to_f64
      last_y = ys.last.to_f64
      PaintHelpers.fill_circle(canvas, last_x - 3.0, last_y, 4.8, @accent.with_alpha(0.24_f32))
      PaintHelpers.fill_circle(canvas, last_x - 3.0, last_y, 2.4, @accent)
    end

    private def paint_uncached(canvas : Graphics::Recorder, width : Float32, height : Float32) : Nil
      w = width.to_f64
      h = height.to_f64
      return unless w > 24 && h > 24

      # Layer 1: Card surface fill
      PaintHelpers.paint_card_fill(canvas, width, height, @palette, radius: 10_f32)

      # Layer 2: Edge-to-edge background sparkline (optionally progressively blurred)
      if @sparkline.size >= 2
        sx = 2.0
        sw = w - 4.0
        sy = 16.0
        base_y = h - 2.0
        sh = {base_y - sy - 8.0, 18.0}.max
        if sw > 24.0
          xs, ys, top_y = sparkline_points(sx, sw, sy, base_y, sh)

          if blur = @backdrop_blur
            card_mesh = PaintHelpers.card_mesh(width, height, radius: 10_f32)
            canvas.progressive_blur(blur, width, height, mesh: card_mesh) do
              paint_sparkline_layer(canvas, xs, ys, top_y, base_y)
            end
          else
            paint_sparkline_layer(canvas, xs, ys, top_y, base_y)
          end

          # Layer 3 (independent): Optional directional surface alpha-gradient fade scrim
          if fade = @backdrop_fade
            scrim_grad = fade.to_gradient(w, @palette.surface)
            PaintHelpers.fill_card_gradient(canvas, width, height, scrim_grad, radius: 10_f32)
          end
        end
      else
        # Subtle right-edge accent wash on non-sparkline cards for visual harmony
        wash_grad = Graphics::LinearGradient.new(
          (w * 0.35).to_f32, 0_f32,
          w.to_f32, 0_f32,
          [
            Graphics::GradientStop.new(0.0_f32, @accent.with_alpha(0.0_f32)),
            Graphics::GradientStop.new(1.0_f32, @accent.with_alpha(0.07_f32)),
          ]
        )
        PaintHelpers.fill_card_gradient(canvas, width, height, wash_grad, radius: 10_f32)
      end

      # Layer 4: Crisp card border on top of the edge-to-edge chart
      PaintHelpers.paint_card_border(canvas, width, height, @palette.border, radius: 10_f32)

      # Layer 5: Overlaid KPI typography with subtle drop shadow over glass/blur
      shadow = PaintHelpers.text_shadow_color(@palette)
      PaintHelpers.paint_text_shadowed(canvas, @title.upcase, 15.0, 13.0, w - 30.0, @family, 9.5_f32, @palette.muted, shadow)
      PaintHelpers.paint_text_shadowed(canvas, @value, 15.0, 31.0, w - 30.0, @mono, 21.5_f32, @palette.text, shadow)
      PaintHelpers.paint_text_shadowed(canvas, @subtitle, 15.0, h - 24.0, w - 30.0, @mono, 10.0_f32, @palette.muted, shadow) unless @subtitle.empty?
    end

    private def sparkline_points(sx, sw, sy, base_y, sh)
      min_v = @sparkline.min
      max_v = @sparkline.max
      span = max_v > min_v ? (max_v - min_v) : 1.0
      step_x = sw / (@sparkline.size - 1).to_f64

      n = @sparkline.size
      xs = Array(Float32).new(n)
      ys = Array(Float32).new(n)
      top_y = base_y.to_f32
      ts = @timestamps_ms
      win_ms = @window_ms || 0_i64
      use_time_x = !!(ts && win_ms > 0 && ts.size == n && ts.last > 0)
      end_ts = use_time_x && ts ? ts.last : 0_i64
      start_ts = use_time_x ? (end_ts - win_ms) : 0_i64
      @sparkline.each_with_index do |v, i|
        px = if use_time_x && ts
               frac_x = ((ts.unsafe_fetch(i) - start_ts).to_f64 / win_ms.to_f64).clamp(0.0, 1.0)
               (sx + frac_x * sw).to_f32
             else
               (sx + i.to_f64 * step_x).to_f32
             end
        py = (sy + sh - ((v - min_v) / span) * sh).to_f32
        xs << px
        ys << py
        top_y = py if py < top_y
      end
      {xs, ys, top_y}
    end
  end
end
