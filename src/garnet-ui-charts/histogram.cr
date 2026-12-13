module Garnet::UI::Charts
  # Optional proportional two-way split header bar (e.g. Pointer-bearing vs Atomic allocations).
  struct SplitRatio
    getter left_label : String
    getter left_value : Float64
    getter left_color : Garnet::Color
    getter right_label : String
    getter right_value : Float64
    getter right_color : Garnet::Color

    def initialize(@left_label, @left_value, @left_color, @right_label, @right_value, @right_color)
    end
  end

  # Ranked horizontal bar entry (e.g. top-N allocating fibers or hottest functions).
  struct RankedItem
    getter label : String
    getter value_text : String
    getter value : Float64

    def initialize(@label, @value_text, @value)
    end
  end

  # Edge-to-edge bucketed vertical histogram chart with glass-luminous split ratio
  # ribbon, independently configurable left-edge progressive blur (`backdrop_blur`)
  # and gradient fade (`backdrop_fade`) behind inset Y-axis labels, frosted ranked
  # top-N bar list, and `HoverPopover`-styled hover tooltips.
  class HistogramChart
    DEFAULT_AXIS_FADE = TimeSeriesChart::DEFAULT_AXIS_FADE
    DEFAULT_AXIS_BLUR = TimeSeriesChart::DEFAULT_AXIS_BLUR

    getter entity : Entity
    property title : String
    property ranked_title : String
    property empty_message : String
    getter palette : Palette
    getter backdrop_fade : GradientFade?
    getter backdrop_blur : Graphics::BackdropBlur?

    @family : Text::FontFamily
    @sans : Text::FontFamily
    @mono : Text::FontFamily
    @labels = [] of String
    @counts = [] of UInt64
    @split : SplitRatio? = nil
    @ranked = [] of RankedItem
    @bar_rects = [] of Tuple(Float64, Float64, Float64, Float64, Int32) # {x, y, w, h, idx}
    @ranked_rects = [] of Tuple(Float64, Float64, Float64, Float64, RankedItem)
    @hover_bar : Int32? = nil
    @hover_ranked : Int32? = nil
    @on_select_ranked : (RankedItem -> Nil)? = nil
    @revision : UInt64 = 1_u64
    @cache = PaintHelpers::DrawingCache.new

    def initialize(
      @title : String,
      @family : Text::FontFamily,
      *,
      sans : Text::FontFamily? = nil,
      mono : Text::FontFamily? = nil,
      @ranked_title : String = "Top Contributors",
      @empty_message : String = "No distribution data yet.",
      @palette : Palette = Palette.dark,
      @backdrop_fade : GradientFade? = DEFAULT_AXIS_FADE,
      @backdrop_blur : Graphics::BackdropBlur? = DEFAULT_AXIS_BLUR,
      height : Float32 = 210_f32,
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
        if pt = event.local_position
          px = pt[0].to_f64
          py = pt[1].to_f64
          r_idx = ranked_index_at(px, py)
          b_idx = r_idx ? nil : bar_index_at(px, py)
          if r_idx != @hover_ranked || b_idx != @hover_bar
            @hover_ranked = r_idx
            @hover_bar = b_idx
            @revision &+= 1
          end
        end
      end
      state.on(:hover_leave) do |_ev|
        if @hover_ranked || @hover_bar
          @hover_ranked = nil
          @hover_bar = nil
          @revision &+= 1
        end
      end
      state.on(:click) do |event|
        if (cb = @on_select_ranked) && (pt = event.local_position)
          if idx = ranked_index_at(pt[0].to_f64, pt[1].to_f64)
            item = @ranked_rects[idx][4]
            event.defer { cb.call(item); nil }
          end
        end
      end
    end

    def on_select_ranked(&block : RankedItem -> Nil) : Nil
      @on_select_ranked = block
      @entity << CursorHint.new(:hand)
    end

    private def ranked_index_at(x : Float64, y : Float64) : Int32?
      @ranked_rects.each_with_index do |(rx, ry, rw, rh, _), idx|
        return idx if x >= rx && x <= rx + rw && y >= ry && y <= ry + rh
      end
      nil
    end

    private def bar_index_at(x : Float64, y : Float64) : Int32?
      @bar_rects.each do |(bx, by, bw, bh, idx)|
        return idx if x >= bx && x <= bx + bw && y >= by && y <= by + bh
      end
      nil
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

    def update(labels : Array(String), counts : Array(UInt64), split : SplitRatio? = nil, ranked : Array(RankedItem) = [] of RankedItem) : Nil
      @labels = labels
      @counts = counts
      @split = split
      @ranked = ranked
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
      return unless w > 24 && h > 24

      shadow = PaintHelpers.text_shadow_color(@palette)
      dark = @palette.surface.red < 0.2_f32

      # Layer 1: Card surface fill
      PaintHelpers.paint_card_fill(canvas, width, height, @palette, radius: 10_f32)

      @bar_rects.clear
      @ranked_rects.clear

      total_cnt = @counts.sum
      if total_cnt == 0 && @split.nil?
        PaintHelpers.paint_card_border(canvas, width, height, @palette.border, radius: 10_f32)
        PaintHelpers.paint_text_shadowed(canvas, @title, 14.0, 12.0, w - 28.0, @family, 12.5_f32, @palette.text, shadow)
        PaintHelpers.paint_text_centered_shadowed(canvas, @empty_message, w * 0.5, h * 0.50, @family, 11.0_f32, @palette.muted, shadow)
        return
      end

      plot_l = 2.0
      plot_r = w - 2.0
      base_y = h - 2.0
      has_split = split_visible?
      plot_t = has_split ? 46.0 : 38.0
      ph = {base_y - plot_t, 24.0}.max

      has_ranked = !@ranked.empty? && w > 380.0
      hist_r = has_ranked ? (plot_l + (plot_r - plot_l) * 0.56) : plot_r
      hist_w = {hist_r - plot_l, 24.0}.max
      steps = 3
      max_c = @counts.empty? ? 1.0 : PaintHelpers.nice_ceiling({@counts.max.to_f64 * 1.15, 1.0}.max)

      layout_buckets(plot_l, plot_t, ph, hist_w)

      draw_distribution(canvas, width, height, total_cnt, plot_l, base_y, plot_t, ph, hist_r, hist_w, steps, max_c)

      # Layer 4 (independent): Optional left-edge gradient fade scrim behind Y-axis labels
      if (fade = @backdrop_fade) && !@counts.empty? && total_cnt > 0
        scrim_grad = fade.to_gradient(w, @palette.surface)
        PaintHelpers.fill_card_gradient(canvas, width, height, scrim_grad, radius: 10_f32)
      end

      draw_split(canvas, plot_l, plot_r, has_split)

      draw_ranking(canvas, w, shadow, dark, base_y, plot_t, ph, has_ranked, hist_r)

      # Layer 6: Crisp rounded card border on top of edge-to-edge fills
      PaintHelpers.paint_card_border(canvas, width, height, @palette.border, radius: 10_f32)

      draw_labels(canvas, w, h, shadow, total_cnt, plot_l, has_split, plot_t, ph, hist_w, steps, max_c)

      draw_histogram_tip(canvas, h, total_cnt, plot_l, plot_r, plot_t, hist_w)
    end

    private def split_visible? : Bool
      if sp = @split
        (sp.left_value + sp.right_value) > 0.0
      else
        false
      end
    end

    private def draw_histogram_tip(canvas, h, total_cnt, plot_l, plot_r, plot_t, hist_w) : Nil
      # Layer 8: Structured HoverPopover-style tooltips
      if (hb = @hover_bar) && hb < @counts.size
        cnt = @counts[hb]
        lbl = @labels[hb]? || "##{hb + 1}"
        pct = total_cnt > 0 ? (cnt.to_f64 / total_cnt.to_f64 * 100.0) : 0.0
        slot = hist_w / @counts.size.to_f64
        cx = plot_l + (hb.to_f64 + 0.5) * slot
        HoverPopover.paint_on_canvas(
          canvas,
          cx, plot_t + 6.0,
          plot_l, plot_t, plot_r, h - 6.0,
          title: "Size Bucket #{lbl}",
          accent: @palette.cyan,
          palette: @palette,
          sans: @sans,
          bold: @family,
          mono: @mono,
          subtitle: "#{pct.round(1)}%",
          rows: [
            HoverRow.new(@palette.cyan, "Allocations", PaintHelpers.format_compact_count(cnt.to_f64)),
            HoverRow.new(nil, "Share of Total", "#{pct.round(1)}%"),
          ],
          min_width: 174.0,
          max_width: 230.0,
        )
      elsif (hr = @hover_ranked) && hr < @ranked_rects.size
        rx, ry, _rw, _rh, item = @ranked_rects[hr]
        top_sum = @ranked.first(5).sum(&.value)
        share = top_sum > 0.0 ? (item.value / top_sum * 100.0) : 0.0
        HoverPopover.paint_on_canvas(
          canvas,
          rx, ry,
          plot_l, plot_t, plot_r, h - 6.0,
          title: item.label,
          accent: @palette.violet,
          palette: @palette,
          sans: @sans,
          bold: @family,
          mono: @mono,
          subtitle: "##{hr + 1}",
          rows: [
            HoverRow.new(@palette.violet, "Allocated", item.value_text),
            HoverRow.new(nil, "Top-N Share", "#{share.round(1)}%"),
          ],
          footer: @on_select_ranked ? "Click to inspect fiber" : nil,
          min_width: 185.0,
          max_width: 265.0,
        )
      end
    end

    private def draw_labels(canvas, w, h, shadow, total_cnt, plot_l, has_split, plot_t, ph, hist_w, steps, max_c) : Nil
      # Layer 7: Inset shadowed header, split legend, and axis labels
      PaintHelpers.paint_text_shadowed(canvas, @title, 14.0, 12.0, w * 0.42, @family, 12.5_f32, @palette.text, shadow)

      if has_split && (sp = @split)
        lx = w - 14.0
        rlw = PaintHelpers.paint_text_right_shadowed(canvas, sp.right_label, lx, 13.0, @mono, 9.5_f32, @palette.text, shadow)
        lx -= rlw + 10.0
        PaintHelpers.fill_circle(canvas, lx + 3.5, 18.5, 3.5, sp.right_color)
        lx -= 12.0
        llw = PaintHelpers.paint_text_right_shadowed(canvas, sp.left_label, lx, 13.0, @mono, 9.5_f32, @palette.text, shadow)
        lx -= llw + 10.0
        PaintHelpers.fill_circle(canvas, lx + 3.5, 18.5, 3.5, sp.left_color)
      end

      # Inset Y-axis count labels tucked below each gridline
      if total_cnt > 0
        (1..steps).each do |i|
          frac = i.to_f64 / steps.to_f64
          y = plot_t + ph * (1.0 - frac)
          lbl = PaintHelpers.format_compact_count(max_c * frac)
          PaintHelpers.paint_text_shadowed(canvas, lbl, 12.0, y + 3.0, 72.0, @mono, 9.5_f32, @palette.muted, shadow)
        end
      end

      # Inset X-axis bucket labels along the bottom edge
      unless @counts.empty?
        slot = hist_w / @counts.size.to_f64
        axis_y = h - 19.0
        @counts.each_index do |idx|
          if lbl = @labels[idx]?
            cx = plot_l + (idx.to_f64 + 0.5) * slot
            col = (@hover_bar == idx) ? @palette.cyan : @palette.muted
            PaintHelpers.paint_text_centered_shadowed(canvas, lbl, cx, axis_y, @mono, 9.0_f32, col, shadow)
          end
        end
      end
    end

    private def draw_ranking(canvas, w, shadow, dark, base_y, plot_t, ph, has_ranked, hist_r) : Nil
      # Layer 5: Frosted ranked top-N glass pill list on right
      if has_ranked
        div_x = hist_r + 6.0
        PaintHelpers.fill_rect(canvas, div_x, plot_t - 2.0, 1.0, ph - 8.0, @palette.border.with_alpha(0.55_f32))

        rx = div_x + 12.0
        rw = {w - rx - 14.0, 60.0}.max
        PaintHelpers.paint_text_shadowed(canvas, @ranked_title, rx, plot_t - 1.0, rw * 0.65, @family, 10.5_f32, @palette.text, shadow)
        if @on_select_ranked
          PaintHelpers.paint_text_right_shadowed(canvas, "click to inspect", rx + rw, plot_t + 0.5, @mono, 8.5_f32, @palette.muted, shadow)
        end

        shown = @ranked.first(5)
        avail_list_h = {base_y - (plot_t + 18.0) - 10.0, 40.0}.max
        row_gap = 5.0
        row_h = ((avail_list_h - row_gap * {shown.size - 1, 0}.max) / {shown.size, 1}.max.to_f64).clamp(18.0, 24.0)
        fy = plot_t + 18.0
        max_v = {shown.first.value, 1.0}.max

        shown.each_with_index do |item, ridx|
          hovered = (@hover_ranked == ridx) && !@on_select_ranked.nil?
          frac = (item.value / max_v).clamp(0.0, 1.0)
          @ranked_rects << {rx, fy, rw, row_h, item}

          well_fill = @palette.surface_inner.with_alpha(dark ? (hovered ? 0.85_f32 : 0.62_f32) : (hovered ? 0.96_f32 : 0.82_f32))
          PaintHelpers.fill_rounded_rect(canvas, rx, fy, rw, row_h, well_fill, radius: 6_f32)

          fill_w = {rw * frac, 6.0}.max
          bar_grad = Graphics::LinearGradient.new(
            0_f32, 0_f32, fill_w.to_f32, 0_f32,
            [
              Graphics::GradientStop.new(0.0_f32, @palette.violet.with_alpha(hovered ? 0.56_f32 : 0.38_f32)),
              Graphics::GradientStop.new(1.0_f32, @palette.violet.with_alpha(hovered ? 0.22_f32 : 0.12_f32)),
            ]
          )
          PaintHelpers.fill_rounded_rect_gradient(canvas, rx, fy, fill_w, row_h, bar_grad, radius: 6_f32)

          bd_col = hovered ? @palette.cyan.with_alpha(0.75_f32) : @palette.border.with_alpha(0.65_f32)
          PaintHelpers.stroke_rounded_rect(canvas, rx, fy, rw, row_h, bd_col, radius: 6_f32)

          ty = fy + (row_h - 11.5) * 0.5
          val_w = PaintHelpers.measure_width(item.value_text, @mono, 9.5_f32).to_f64
          name_max = {rw - val_w - 18.0, 32.0}.max
          short = PaintHelpers.truncate_text(item.label, name_max.to_f32, 9.5_f32) || item.label
          PaintHelpers.paint_text_shadowed(canvas, short, rx + 7.0, ty, name_max, @mono, 9.5_f32, @palette.text, shadow)
          PaintHelpers.paint_text_right_shadowed(canvas, item.value_text, rx + rw - 7.0, ty, @mono, 9.5_f32, hovered ? @palette.cyan : @palette.text, shadow)
          fy += row_h + row_gap
        end
      end
    end

    private def draw_split(canvas, plot_l, plot_r, has_split) : Nil
      # Sleek full-width luminous Pointer vs Atomic split ribbon right under header
      if has_split && (sp = @split)
        tot = sp.left_value + sp.right_value
        ribbon_w = plot_r - plot_l
        l_frac = (sp.left_value / tot).clamp(0.0, 1.0)
        lw = ribbon_w * l_frac
        ry = 34.0
        rh = 4.0
        if lw > 1.0
          l_grad = Graphics::LinearGradient.new(
            0_f32, 0_f32, 1_f32, 0_f32,
            [
              Graphics::GradientStop.new(0.0_f32, sp.left_color.with_alpha(0.92_f32)),
              Graphics::GradientStop.new(1.0_f32, sp.left_color.with_alpha(0.66_f32)),
            ]
          )
          PaintHelpers.fill_rect_gradient(canvas, plot_l, ry, {lw - 1.0, 1.0}.max, rh, l_grad)
        end
        rw_seg = ribbon_w - lw
        if rw_seg > 1.0
          r_grad = Graphics::LinearGradient.new(
            0_f32, 0_f32, 1_f32, 0_f32,
            [
              Graphics::GradientStop.new(0.0_f32, sp.right_color.with_alpha(0.66_f32)),
              Graphics::GradientStop.new(1.0_f32, sp.right_color.with_alpha(0.92_f32)),
            ]
          )
          PaintHelpers.fill_rect_gradient(canvas, plot_l + lw + 1.0, ry, {rw_seg - 1.0, 1.0}.max, rh, r_grad)
        end
      end
    end

    private def draw_distribution(canvas, width, height, total_cnt, plot_l, base_y, plot_t, ph, hist_r, hist_w, steps, max_c) : Nil
      # Layers 2-3: Horizontal gridlines & luminous gradient histogram bars
      # (optionally progressively blurred along the left Y-axis edge).
      draw_plot_layers = ->(c : Graphics::Recorder) do
        (1..steps).each do |i|
          frac = i.to_f64 / steps.to_f64
          y = plot_t + ph * (1.0 - frac)
          PaintHelpers.grid_h_line(c, plot_l, hist_r, y, @palette.grid)
        end

        unless @counts.empty?
          slot = hist_w / @counts.size.to_f64
          bar_w = (slot * 0.66).clamp(6.0, 42.0)
          @counts.each_with_index do |cnt, idx|
            sx = plot_l + idx.to_f64 * slot
            bx = sx + (slot - bar_w) * 0.5
            hovered = (@hover_bar == idx)
            if hovered
              PaintHelpers.fill_rect(c, sx, plot_t, slot, ph, @palette.crosshair.with_alpha(0.14_f32))
            end

            bh = cnt > 0 ? {(cnt.to_f64 / max_c) * ph, 3.0}.max : 0.0
            if bh > 0.0
              by = base_y - bh
              top_a = hovered ? 0.96_f32 : 0.84_f32
              mid_a = hovered ? 0.56_f32 : 0.42_f32
              bot_a = hovered ? 0.22_f32 : 0.12_f32
              grad = Graphics::LinearGradient.new(
                0_f32, 0_f32, 0_f32, 1_f32,
                [
                  Graphics::GradientStop.new(0.0_f32, @palette.cyan.with_alpha(top_a)),
                  Graphics::GradientStop.new(0.55_f32, @palette.cyan.with_alpha(mid_a)),
                  Graphics::GradientStop.new(1.0_f32, @palette.cyan.with_alpha(bot_a)),
                ]
              )
              PaintHelpers.fill_rect_gradient(c, bx, by, bar_w, bh, grad)
              PaintHelpers.fill_rect(c, bx, by, bar_w, 1.5, @palette.cyan.with_alpha(hovered ? 1.0_f32 : 0.92_f32))
            end
          end
        end
      end

      if (blur = @backdrop_blur) && !@counts.empty? && total_cnt > 0
        card_mesh = PaintHelpers.card_mesh(width, height, radius: 10_f32)
        canvas.progressive_blur(blur, width, height, mesh: card_mesh) do
          draw_plot_layers.call(canvas)
        end
      else
        draw_plot_layers.call(canvas)
      end
    end

    private def layout_buckets(plot_l, plot_t, ph, hist_w) : Nil
      # Precompute bucket bar geometry
      unless @counts.empty?
        slot = hist_w / @counts.size.to_f64
        @counts.each_with_index do |_cnt, idx|
          sx = plot_l + idx.to_f64 * slot
          @bar_rects << {sx, plot_t, slot, ph, idx}
        end
      end
    end
  end
end
