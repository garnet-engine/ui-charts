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

  # Bucketed vertical histogram chart with optional split ratio header bar and
  # optional top-N ranked horizontal bar list alongside.
  class HistogramChart
    getter entity : Entity
    property title : String
    property ranked_title : String
    property empty_message : String
    getter palette : Palette

    @family : Text::FontFamily
    @mono : Text::FontFamily
    @labels = [] of String
    @counts = [] of UInt64
    @split : SplitRatio? = nil
    @ranked = [] of RankedItem
    @ranked_rects = [] of Tuple(Float64, Float64, Float64, Float64, RankedItem)
    @hover_ranked : Int32? = nil
    @on_select_ranked : (RankedItem -> Nil)? = nil
    @revision : UInt64 = 1_u64
    @cache = PaintHelpers::DrawingCache.new

    def initialize(
      @title : String,
      @family : Text::FontFamily,
      *,
      mono : Text::FontFamily? = nil,
      @ranked_title : String = "Top Contributors",
      @empty_message : String = "No distribution data yet.",
      @palette : Palette = Palette.dark,
      height : Float32 = 210_f32,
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
        if pt = ev.local_position
          idx = ranked_index_at(pt[0].to_f64, pt[1].to_f64)
          if idx != @hover_ranked
            @hover_ranked = idx
            @revision &+= 1
          end
        end
      end
      state.on(:hover_leave) do |_ev|
        if @hover_ranked
          @hover_ranked = nil
          @revision &+= 1
        end
      end
      state.on(:click) do |ev|
        if (cb = @on_select_ranked) && (pt = ev.local_position)
          if idx = ranked_index_at(pt[0].to_f64, pt[1].to_f64)
            item = @ranked_rects[idx][4]
            ev.defer { cb.call(item); nil }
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

    def palette=(@palette : Palette) : Nil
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

      PaintHelpers.paint_card(canvas, width, height, @palette)
      PaintHelpers.paint_text(canvas, @title, 16.0, 14.0, w - 32.0, @family, 12.5_f32, @palette.text)

      total_cnt = @counts.sum
      if total_cnt == 0 && @split.nil?
        PaintHelpers.paint_text(canvas, @empty_message, 16.0, h * 0.50, w - 32.0, @family, 11.0_f32, @palette.muted)
        return
      end

      pad_x = 18.0
      plot_top = 42.0

      if sp = @split
        tot = sp.left_value + sp.right_value
        if tot > 0.0
          bw = w - pad_x * 2.0
          l_frac = (sp.left_value / tot).clamp(0.0, 1.0)
          r_frac = 1.0 - l_frac
          PaintHelpers.fill_rect(canvas, pad_x, plot_top, bw, 12.0, sp.left_color.with_alpha(0.80_f32))
          if r_frac > 0.005
            PaintHelpers.fill_rect(canvas, pad_x + bw * l_frac, plot_top, bw * r_frac, 12.0, sp.right_color.with_alpha(0.85_f32))
          end
          PaintHelpers.paint_text(canvas, sp.left_label, pad_x, plot_top + 16.0, bw * 0.55, @mono, 9.5_f32, sp.left_color)
          PaintHelpers.paint_text_right(canvas, sp.right_label, pad_x + bw, plot_top + 16.0, @mono, 9.5_f32, sp.right_color)
          plot_top += 38.0
        end
      end

      has_ranked = !@ranked.empty?
      left_w = has_ranked ? (w - pad_x * 2.0 - 18.0) * 0.56 : (w - pad_x * 2.0)
      plot_h = {h - plot_top - 24.0, 24.0}.max

      # Vertical histogram buckets
      unless @counts.empty?
        max_c = {@counts.max.to_f64, 1.0}.max
        slot = left_w / @counts.size.to_f64
        bar_w = (slot * 0.65).clamp(6.0, 36.0)
        @counts.each_with_index do |cnt, idx|
          bx = pad_x + idx.to_f64 * slot + (slot - bar_w) / 2.0
          bh = (cnt.to_f64 / max_c) * plot_h
          by = plot_top + plot_h - bh
          PaintHelpers.fill_rect(canvas, bx, by, bar_w, {bh, 2.0}.max, @palette.cyan.with_alpha(0.82_f32))
          if lbl = @labels[idx]?
            PaintHelpers.paint_text(canvas, lbl, bx, plot_top + plot_h + 4.0, slot, @mono, 9.0_f32, @palette.muted)
          end
        end
      end

      # Optional ranked list on right
      @ranked_rects.clear
      if has_ranked
        rx = pad_x + left_w + 18.0
        rw = w - rx - pad_x
        PaintHelpers.paint_text(canvas, @ranked_title, rx, plot_top - 2.0, rw, @family, 10.5_f32, @palette.text)
        fy = plot_top + 16.0
        max_v = {@ranked.first.value, 1.0}.max
        @ranked.first(5).each_with_index do |item, ridx|
          hovered = (@hover_ranked == ridx) && !@on_select_ranked.nil?
          frac = (item.value / max_v).clamp(0.0, 1.0)
          @ranked_rects << {rx, fy, rw, 16.0, item}
          PaintHelpers.fill_rect(canvas, rx, fy, rw, 16.0, @palette.surface_inner)
          PaintHelpers.fill_rect(canvas, rx, fy, {rw * frac, 3.0}.max, 16.0, @palette.violet.with_alpha(hovered ? 0.62_f32 : 0.42_f32))
          PaintHelpers.stroke_rect(canvas, rx, fy, rw, 16.0, @palette.cyan.with_alpha(0.65_f32), 1.0) if hovered
          short = item.label.size > 18 ? "#{item.label[0, 17]}…" : item.label
          PaintHelpers.paint_text(canvas, short, rx + 5.0, fy + 2.0, rw * 0.62, @mono, 9.5_f32, @palette.text)
          PaintHelpers.paint_text_right(canvas, item.value_text, rx + rw - 5.0, fy + 2.0, @mono, 9.5_f32, @palette.cyan)
          fy += 20.0
        end
      end
    end
  end
end
