require "garnet-ui"
require "garnet-graphics"
require "./palette"
require "./hover_popover"

module Garnet::UI::Charts
  # One colored stacked segment inside an `OverviewStrip` bucket.
  record OverviewSegment,
    value : Float64,
    color : Garnet::Color

  # One time bucket rendered on `OverviewStrip`.
  record OverviewBucket,
    index : Int32,
    start_ms : Float64,
    end_ms : Float64,
    segments : Array(OverviewSegment),
    marker_color : Garnet::Color? = nil,
    trend_value : Float64 = 0.0,
    tip_title : String = "",
    tip_subtitle : String? = nil,
    tip_accent : Garnet::Color = Garnet::Color::WHITE,
    tip_rows : Array(HoverRow) = [] of HoverRow,
    tip_lines : Array(String) = [] of String do
    def total_value : Float64
      segments.sum(&.value)
    end
  end

  # General-purpose Chrome DevTools-style top Overview Activity Strip.
  # Displays an elapsed timing ruler, stacked colored bars per time bucket,
  # optional top-edge event markers (e.g. GC pauses), an optional overlaid
  # trend polyline (e.g. Allocations or GPU time) with contrast halo + hover dot,
  # click/drag time-range selection with outside dimming, cursor-anchored wheel
  # zoom, and bidirectional `normalized_window` sync with `FlameTimeline`.
  class OverviewStrip
    RULER_H  = 17_f32
    SCROLL_H =  6_f32
    MIN_ZOOM =    1.0
    MAX_ZOOM = 5000.0

    property buckets = [] of OverviewBucket
    property span_ms : Float64 = 0.0
    property selected_range_ms : Tuple(Float64, Float64)? = nil
    property trend_color : Garnet::Color? = nil
    property trend_peak_label : String? = nil
    property palette : Palette
    property sans : Garnet::Text::FontFamily
    property mono : Garnet::Text::FontFamily
    property on_select_range : Proc(Tuple(Float64, Float64)?, Nil)? = nil
    property on_view_changed : Proc(Nil)? = nil

    getter zoom : Float64 = 1.0
    getter pan_ms : Float64 = 0.0

    @dragging = false
    @panning = false
    @drag_anchor_ms : Float64? = nil
    @drag_end_ms : Float64? = nil
    @pan_start_x : Float32 = 0_f32
    @pan_start_ms : Float64 = 0.0
    @last_width : Float32 = 800_f32
    @last_height : Float32 = 76_f32
    @last_local_x : Float32? = nil
    @interaction : Garnet::UI::Interaction? = nil
    @hovered_bucket : Int32? = nil
    @hover_x : Float32 = 0_f32
    @hover_y : Float32 = 0_f32

    def initialize(@sans : Garnet::Text::FontFamily, *, mono : Garnet::Text::FontFamily? = nil, @palette : Palette = Palette.dark)
      @mono = mono || @sans
    end

    def visible_duration_ms : Float64
      {@span_ms, 0.001}.max / @zoom.clamp(MIN_ZOOM, MAX_ZOOM)
    end

    def normalized_window : Tuple(Float64, Float64)
      total = {@span_ms, 0.001}.max
      {(@pan_ms / total).clamp(0.0, 1.0), (visible_duration_ms / total).clamp(1.0 / MAX_ZOOM, 1.0)}
    end

    def set_normalized_window(norm_start : Float64, norm_span : Float64) : Nil
      total = {@span_ms, 0.001}.max
      clamped_span = norm_span.clamp(1.0 / MAX_ZOOM, 1.0)
      @zoom = (1.0 / clamped_span).clamp(MIN_ZOOM, MAX_ZOOM)
      vis = visible_duration_ms
      max_pan = (total - vis).clamp(0.0, total)
      @pan_ms = (norm_start.clamp(0.0, 1.0) * total).clamp(0.0, max_pan)
    end

    def reset_view : Nil
      @zoom = 1.0
      @pan_ms = 0.0
      @selected_range_ms = nil
    end

    def attach(entity : Garnet::Entity) : Nil
      entity << Garnet::UI::Bounds.new unless entity[Garnet::UI::Bounds]?
      entity << Garnet::UI::ContentPaint.new do |canvas, width, height|
        @last_width = width if width > 1_f32
        @last_height = height if height > 1_f32
        draw(canvas, width, height)
      end
      entity << Garnet::UI::WheelHandler.event do |wheel|
        handle_wheel(entity, wheel)
      end
      interactive = entity[Garnet::UI::Interactive]? || Garnet::UI::Interactive.new.tap { |comp| entity << comp }
      state = interactive.state
      @interaction = state
      state.on(:pointer_down) { |event| handle_down(event) }
      state.on(:pointer_move) { |event| handle_move(event) }
      state.on(:pointer_up) { |event| handle_up(event) }
      state.on(:pointer_cancel) { |_ev| @dragging = false; @panning = false; @drag_anchor_ms = nil; @drag_end_ms = nil }
    end

    def hover_tip : HoverTip?
      return unless @interaction.try(&.hovered?)
      idx = @hovered_bucket || return
      b = @buckets[idx]? || return
      title = b.tip_title.empty? ? "#{PaintHelpers.format_duration_ms(b.start_ms)} – #{PaintHelpers.format_duration_ms(b.end_ms)}" : b.tip_title
      HoverTip.new(
        key: "overview:#{idx}",
        title: title,
        accent: b.tip_accent,
        lines: b.tip_lines,
        x: @hover_x,
        y: @hover_y,
        subtitle: b.tip_subtitle,
        rows: b.tip_rows
      )
    end

    private def x_to_ms(local_x : Float32) : Float64
      w = @last_width.clamp(1_f32, 100_000_f32)
      frac = (local_x / w).clamp(0_f32, 1_f32).to_f64
      @pan_ms + frac * visible_duration_ms
    end

    private def ms_to_x(ms : Float64, width : Float32) : Float32
      vis = visible_duration_ms
      return 0_f32 if vis <= 0.0
      (((ms - @pan_ms) / vis) * width).to_f32
    end

    private def handle_wheel(entity : Garnet::Entity, wheel : Garnet::UI::Wheel) : Tuple(Float32, Float32)
      return {0_f32, 0_f32} if @span_ms <= 0.0
      bounds_x = entity[Garnet::UI::Bounds]?.try(&.rect.try(&.x))
      local_x = bounds_x ? (wheel.x - bounds_x) : (@last_local_x || (@last_width * 0.5_f32))
      if wheel.delta_x.abs > wheel.delta_y.abs || wheel.modifiers.shift?
        delta = wheel.delta_x.abs > 0.01_f32 ? wheel.delta_x : wheel.delta_y
        max_pan = (@span_ms - visible_duration_ms).clamp(0.0, @span_ms)
        @pan_ms = (@pan_ms + (delta / @last_width.clamp(1_f32, 10_000_f32)) * visible_duration_ms * 2.0).clamp(0.0, max_pan)
        @on_view_changed.try &.call
        {wheel.delta_x, wheel.delta_y}
      elsif wheel.delta_y != 0_f32
        frac = (local_x / @last_width.clamp(1_f32, 10_000_f32)).clamp(0_f32, 1_f32).to_f64
        factor = wheel.delta_y < 0 ? 1.35 : (1.0 / 1.35)
        old_vis = visible_duration_ms
        anchor = @pan_ms + old_vis * frac
        @zoom = (@zoom * factor).clamp(MIN_ZOOM, MAX_ZOOM)
        new_vis = visible_duration_ms
        max_pan = (@span_ms - new_vis).clamp(0.0, @span_ms)
        @pan_ms = (anchor - new_vis * frac).clamp(0.0, max_pan)
        if factor < 1.0 && @zoom <= 1.001 && @selected_range_ms
          @selected_range_ms = nil
          @on_select_range.try &.call(nil)
        end
        @on_view_changed.try &.call
        {0_f32, wheel.delta_y}
      else
        {0_f32, 0_f32}
      end
    end

    private def handle_down(event : Garnet::UI::Event) : Nil
      return if @span_ms <= 0.0
      pos = event.local_position || return
      x = pos[0]
      @last_local_x = x
      if event.modifiers.shift? && @zoom > 1.001
        @panning = true
        @pan_start_x = x
        @pan_start_ms = @pan_ms
      else
        @dragging = true
        t = x_to_ms(x)
        @drag_anchor_ms = t
        @drag_end_ms = t
      end
    end

    private def handle_move(event : Garnet::UI::Event) : Nil
      @hover_x = event.x
      @hover_y = event.y
      pos = event.local_position || return
      x = pos[0]
      @last_local_x = x
      if @panning
        dx = x - @pan_start_x
        delta_ms = -(dx / @last_width.clamp(1_f32, 10_000_f32)) * visible_duration_ms
        max_pan = (@span_ms - visible_duration_ms).clamp(0.0, @span_ms)
        @pan_ms = (@pan_start_ms + delta_ms).clamp(0.0, max_pan)
        @on_view_changed.try &.call
        return
      end
      if @dragging
        @drag_end_ms = x_to_ms(x)
        return
      end
      if !@buckets.empty? && @span_ms > 0.0
        t = x_to_ms(x)
        idx = ((t / @span_ms) * @buckets.size).floor.to_i32
        @hovered_bucket = (idx >= 0 && idx < @buckets.size) ? idx : nil
      else
        @hovered_bucket = nil
      end
    end

    private def handle_up(event : Garnet::UI::Event) : Nil
      if @panning
        @panning = false
        return
      end
      return unless @dragging
      @dragging = false
      a = @drag_anchor_ms
      b = @drag_end_ms
      @drag_anchor_ms = nil
      @drag_end_ms = nil
      return unless a && b
      lo, hi = a <= b ? {a, b} : {b, a}
      min_span = visible_duration_ms * 0.015
      event.defer do
        if (hi - lo) >= min_span
          @selected_range_ms = {lo, hi}
          target_zoom = (@span_ms / {hi - lo, 0.001}.max).clamp(MIN_ZOOM, MAX_ZOOM)
          @zoom = target_zoom
          max_pan = (@span_ms - visible_duration_ms).clamp(0.0, @span_ms)
          @pan_ms = lo.clamp(0.0, max_pan)
          @on_select_range.try &.call({lo, hi})
          @on_view_changed.try &.call
        else
          @selected_range_ms = nil
          @zoom = 1.0
          @pan_ms = 0.0
          @on_select_range.try &.call(nil)
          @on_view_changed.try &.call
        end
      end
    end

    private def dark? : Bool
      @palette.surface.red < 0.2_f32
    end

    FOCUS_LENS_BLUR = Graphics::BackdropBlur.new(4.0_f32)
    RULER_BLUR      = Graphics::BackdropBlur.new(4.5_f32)

    def draw(canvas : Graphics::Recorder, width : Float32, height : Float32) : Nil
      @hovered_bucket = nil unless @interaction.try(&.hovered?)

      shadow = PaintHelpers.text_shadow_color(@palette)
      bg = dark? ? Palette.rgb(0x0d121c) : @palette.surface_inner
      ruler_tint = dark? ? Palette.rgba(0x131a27, 0.72_f32) : @palette.surface.with_alpha(0.76_f32)
      PaintHelpers.fill_rect(canvas, 0.0, 0.0, width.to_f64, height.to_f64, bg)
      return if @buckets.empty? || @span_ms <= 0.0 || width <= 8_f32 || height <= 24_f32

      zoomed = @zoom > 1.001
      bottom_pad = zoomed ? (SCROLL_H + 3_f32) : 2_f32
      usable_h = (height - RULER_H - bottom_pad - 2_f32).clamp(6_f32, height)
      plot_bottom = height - bottom_pad
      vis_start = @pan_ms
      vis_dur = visible_duration_ms
      ticks = 8

      # Vertical gridlines
      ticks.times do |step|
        gx = 1_f32 + ((width - 2_f32) * step / ticks.to_f32)
        PaintHelpers.fill_rect(canvas, gx.to_f64, RULER_H.to_f64, 1.0, (plot_bottom - RULER_H).to_f64, @palette.grid)
      end

      draw_activity_bars(canvas, width, usable_h, plot_bottom, vis_start, vis_dur)

      # Overlaid trend polyline (e.g. Allocations or GPU ms) with soft gradient area glow
      draw_trend_line(canvas, width, RULER_H, plot_bottom, usable_h, vis_start, vis_dur, shadow)

      draw_selection_curtains(canvas, width, height, plot_bottom)

      # Frosted top timing ruler strip
      canvas.save do
        canvas.translate(1_f32, 1_f32)
        canvas.backdrop_blur(RULER_BLUR, width - 2_f32, RULER_H - 1_f32)
      end
      PaintHelpers.fill_rect(canvas, 1.0, 1.0, (width - 2_f32).to_f64, (RULER_H - 1_f32).to_f64, ruler_tint)
      PaintHelpers.fill_rect(canvas, 1.0, (RULER_H - 1_f32).to_f64, (width - 2_f32).to_f64, 1.0, @palette.border)
      ticks.times do |step|
        gx = 1_f32 + ((width - 2_f32) * step / ticks.to_f32)
        t_ms = vis_start + vis_dur * step / ticks.to_f64
        PaintHelpers.paint_text_shadowed(canvas, PaintHelpers.format_duration_ms(t_ms), (gx + 4_f32).to_f64, 2.5, 80.0, @mono, 9.5_f32, @palette.muted, shadow)
      end

      if zoomed
        bar_y = height - SCROLL_H - 1_f32
        PaintHelpers.fill_rect(canvas, 1.0, bar_y.to_f64, (width - 2_f32).to_f64, SCROLL_H.to_f64, ruler_tint)
        thumb_w = ((vis_dur / @span_ms) * (width - 2_f32)).to_f32.clamp(18_f32, width - 2_f32)
        thumb_x = 1_f32 + ((@pan_ms / @span_ms) * (width - 2_f32)).to_f32
        PaintHelpers.fill_rect(canvas, thumb_x.clamp(1_f32, width - 1_f32 - thumb_w).to_f64, (bar_y + 1_f32).to_f64,
          thumb_w.to_f64, (SCROLL_H - 2_f32).to_f64, @palette.cyan.with_alpha(0.8_f32))
      end

      PaintHelpers.stroke_rect(canvas, 0.0, 0.0, width.to_f64, height.to_f64, @palette.border, 1.0)
    end

    private def draw_selection_curtains(canvas, width, height, plot_bottom) : Nil
      # Frosted focus-lens curtains outside active selection/drag range
      dim_col = dark? ? Palette.rgba(0x060910, 0.44_f32) : Palette.rgba(0x0f172a, 0.12_f32)
      edge_col = @palette.cyan
      active_range = if @dragging && (a = @drag_anchor_ms) && (b = @drag_end_ms)
                       a <= b ? {a, b} : {b, a}
                     else
                       @selected_range_ms
                     end
      if rng = active_range
        rx0 = ms_to_x(rng[0], width).clamp(1_f32, width - 1_f32)
        rx1 = ms_to_x(rng[1], width).clamp(1_f32, width - 1_f32)
        curtain_h = (plot_bottom - RULER_H).clamp(1_f32, height)
        if rx0 > 2_f32
          lw = rx0 - 1_f32
          canvas.save do
            canvas.translate(1_f32, RULER_H)
            canvas.backdrop_blur(FOCUS_LENS_BLUR, lw, curtain_h)
          end
          PaintHelpers.fill_rect(canvas, 1.0, RULER_H.to_f64, lw.to_f64, curtain_h.to_f64, dim_col)
        end
        if rx1 < width - 2_f32
          rw = width - 1_f32 - rx1
          canvas.save do
            canvas.translate(rx1, RULER_H)
            canvas.backdrop_blur(FOCUS_LENS_BLUR, rw, curtain_h)
          end
          PaintHelpers.fill_rect(canvas, rx1.to_f64, RULER_H.to_f64, rw.to_f64, curtain_h.to_f64, dim_col)
        end
        PaintHelpers.fill_rect(canvas, rx0.to_f64, RULER_H.to_f64, 1.5, curtain_h.to_f64, edge_col)
        PaintHelpers.fill_rect(canvas, (rx1 - 1.5_f32).clamp(1_f32, width - 2.5_f32).to_f64, RULER_H.to_f64, 1.5, curtain_h.to_f64, edge_col)
      end
    end

    private def draw_activity_bars(canvas, width, usable_h, plot_bottom, vis_start, vis_dur) : Nil
      # Stacked vertical-gradient activity bars per bucket
      max_total = @buckets.max_of?(&.total_value) || 1.0
      max_total = 0.001 if max_total <= 0.001

      @buckets.each_with_index do |b, idx|
        next if b.end_ms < vis_start || b.start_ms > vis_start + vis_dur
        x0 = ms_to_x(b.start_ms, width).clamp(1_f32, width - 1_f32)
        x1 = ms_to_x(b.end_ms, width).clamp(1_f32, width - 1_f32)
        bw = {x1 - x0 - 0.5_f32, 1.5_f32}.max
        next if x0 >= width - 1_f32
        bw = {bw, width - 1_f32 - x0}.min

        y_cursor = plot_bottom
        b.segments.each do |seg|
          next if seg.value <= 0.0
          avail = {y_cursor - RULER_H, 0_f32}.max
          break if avail <= 0_f32
          h = ((seg.value / max_total) * usable_h).to_f32.clamp(1_f32, avail)
          y_cursor -= h
          if h >= 4_f32
            bar_grad = Graphics::LinearGradient.new(
              0_f32, 0_f32, 0_f32, 1_f32,
              [
                Graphics::GradientStop.new(0.0_f32, seg.color),
                Graphics::GradientStop.new(1.0_f32, seg.color.with_alpha(seg.color.alpha * 0.42_f32)),
              ]
            )
            PaintHelpers.fill_rect_gradient(canvas, x0.to_f64, y_cursor.to_f64, bw.to_f64, h.to_f64, bar_grad)
          else
            PaintHelpers.fill_rect(canvas, x0.to_f64, y_cursor.to_f64, bw.to_f64, h.to_f64, seg.color)
          end
        end

        if mc = b.marker_color
          PaintHelpers.fill_rect(canvas, x0.to_f64, (RULER_H + 1_f32).to_f64, {bw, 2.5_f32}.max.to_f64, 3.0, mc)
        end
        if @hovered_bucket == idx
          PaintHelpers.fill_rect(canvas, x0.to_f64, RULER_H.to_f64, bw.to_f64, (plot_bottom - RULER_H).to_f64, @palette.cyan.with_alpha(0.18_f32))
        end
      end
    end

    private def draw_trend_line(
      canvas : Graphics::Recorder,
      width : Float32,
      top_y : Float32,
      plot_bottom : Float32,
      usable_h : Float32,
      vis_start : Float64,
      vis_dur : Float64,
      shadow : Garnet::Color,
    ) : Nil
      tcol = @trend_color || return
      max_trend = @buckets.max_of?(&.trend_value) || 0.0
      return if max_trend <= 0.0

      plot_h = (usable_h - 4_f32).clamp(6_f32, usable_h)
      xs = Array(Float32).new(@buckets.size)
      ys = Array(Float32).new(@buckets.size)
      min_cy = plot_bottom
      hovered_pt : Tuple(Float64, Float64)? = nil

      @buckets.each_with_index do |b, idx|
        next if b.end_ms < vis_start || b.start_ms > vis_start + vis_dur
        mid_ms = (b.start_ms + b.end_ms) * 0.5
        cx = ms_to_x(mid_ms, width).clamp(1_f32, width - 1_f32)
        ratio = (b.trend_value / max_trend).clamp(0.0, 1.0)
        cy = (plot_bottom - 2_f32 - (ratio * plot_h).to_f32).clamp(top_y + 4_f32, plot_bottom - 2_f32)
        xs << cx
        ys << cy
        min_cy = cy if cy < min_cy
        hovered_pt = {cx.to_f64, cy.to_f64} if @hovered_bucket == idx
      end

      return if xs.size < 2
      if plot_bottom - min_cy > 3_f32
        trend_grad = Graphics::LinearGradient.new(
          0_f32, min_cy, 0_f32, plot_bottom,
          [
            Graphics::GradientStop.new(0.0_f32, tcol.with_alpha(0.18_f32)),
            Graphics::GradientStop.new(0.75_f32, tcol.with_alpha(0.04_f32)),
            Graphics::GradientStop.new(1.0_f32, tcol.with_alpha(0.0_f32)),
          ]
        )
        PaintHelpers.fill_area_strip(canvas, xs, ys, plot_bottom, tcol, gradient: trend_grad)
      end

      stroke_trend(canvas, xs, ys, tcol, hovered_pt)

      if lbl = @trend_peak_label
        PaintHelpers.paint_text_right_shadowed(canvas, lbl, (width - 8_f32).to_f64, (top_y + 3_f32).to_f64, @mono, 9_f32, tcol, shadow)
      end
    end

    private def stroke_trend(canvas, xs, ys, tcol, hovered_pt) : Nil
      halo = dark? ? Palette.rgba(0x060910, 0.78_f32) : Palette.rgba(0xffffff, 0.85_f32)
      PaintHelpers.stroke_polyline(canvas, xs, ys, 3.4_f32, halo)
      PaintHelpers.stroke_polyline(canvas, xs, ys, 1.8_f32, tcol)

      if pt = hovered_pt
        PaintHelpers.fill_circle(canvas, pt[0], pt[1], 4.4, halo)
        PaintHelpers.fill_circle(canvas, pt[0], pt[1], 2.8, tcol)
      end
    end
  end
end
