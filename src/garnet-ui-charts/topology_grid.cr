module Garnet::UI::Charts
  # One row inside a topology group card (e.g. a scheduler thread or worker lane).
  struct TopologyNode
    getter name : String
    getter status_color : Garnet::Color
    getter metric_fraction : Float64
    getter metric_label : String

    def initialize(@name, @status_color, @metric_fraction = 0.0, @metric_label = "")
    end
  end

  # One group card in a `TopologyGrid` (e.g. an Execution Context or Thread Pool).
  struct TopologyGroup
    getter title : String
    getter badge : String
    getter accent : Garnet::Color
    getter summary : String
    getter nodes : Array(TopologyNode)
    getter stepper_label : String?

    def initialize(
      @title,
      @badge,
      @accent,
      @summary,
      @nodes = [] of TopologyNode,
      @stepper_label = nil,
    )
    end
  end

  # Visual multi-card topology canvas rendering groups, status dots, badges,
  # per-node utilization/queue progress bars, direct click-to-inspect cards,
  # and optional inline `− / +` stepper controls per group.
  class TopologyGrid
    getter entity : Entity
    property title : String
    property empty_message : String
    getter palette : Palette

    @family : Text::FontFamily
    @mono : Text::FontFamily
    @groups = [] of TopologyGroup
    @group_rects = [] of Tuple(Float64, Float64, Float64, Float64, TopologyGroup)
    @stepper_rects = [] of Tuple(Float64, Float64, Float64, Float64, TopologyGroup, Int32)
    @hover_group : Int32? = nil
    @hover_stepper : Int32? = nil
    @on_select : (TopologyGroup -> Nil)? = nil
    @on_adjust : (TopologyGroup, Int32 -> Nil)? = nil
    @auto_height : Bool
    @row_height : Float32
    @current_height : Float32
    @revision : UInt64 = 1_u64
    @cache = PaintHelpers::DrawingCache.new

    def initialize(
      @title : String,
      @family : Text::FontFamily,
      *,
      mono : Text::FontFamily? = nil,
      @empty_message : String = "No topology groups reported.",
      @palette : Palette = Palette.dark,
      height : Float32 = 260_f32,
      @auto_height : Bool = false,
      @row_height : Float32 = 152_f32,
      test_id : String? = nil,
    )
      @mono = mono || @family
      @current_height = height
      @entity = Widgets.panel(Style.new(
        layout: L::Style.new(grow: 1_f32, min_width: 260_f32, height: L::Length.points(height), shrink: 0_f32),
        clip: true
      ))
      @entity << Interactive.new
      @entity << Semantics.new(:image, @title, test_id: test_id)
      @entity << ContentPaint.new { |canvas, w, h| paint(canvas, w, h) }

      state = @entity[Interactive].state
      state.on(:pointer_move) do |ev|
        if pt = ev.local_position
          px = pt[0].to_f64
          py = pt[1].to_f64
          hs = stepper_index_at(px, py)
          hg = group_index_at(px, py)
          if hs != @hover_stepper || hg != @hover_group
            @hover_stepper = hs
            @hover_group = hg
            @revision &+= 1
          end
        end
      end
      state.on(:hover_leave) do |_ev|
        if @hover_stepper || @hover_group
          @hover_stepper = nil
          @hover_group = nil
          @revision &+= 1
        end
      end
      state.on(:click) do |ev|
        if pt = ev.local_position
          px = pt[0].to_f64
          py = pt[1].to_f64
          if (adj_cb = @on_adjust) && (sidx = stepper_index_at(px, py))
            _, _, _, _, adj_grp, delta = @stepper_rects[sidx]
            ev.defer { adj_cb.call(adj_grp, delta); nil }
          elsif (sel_cb = @on_select) && (gidx = group_index_at(px, py))
            sel_grp = @group_rects[gidx][4]
            ev.defer { sel_cb.call(sel_grp); nil }
          end
        end
      end
    end

    def on_select(&block : TopologyGroup -> Nil) : Nil
      @on_select = block
      @entity << CursorHint.new(:hand)
      @revision &+= 1
    end

    def on_adjust(&block : TopologyGroup, Int32 -> Nil) : Nil
      @on_adjust = block
      @entity << CursorHint.new(:hand)
      @revision &+= 1
    end

    private def stepper_index_at(x : Float64, y : Float64) : Int32?
      @stepper_rects.each_with_index do |(rx, ry, rw, rh, _, _), idx|
        return idx if x >= rx && x <= rx + rw && y >= ry && y <= ry + rh
      end
      nil
    end

    private def group_index_at(x : Float64, y : Float64) : Int32?
      @group_rects.each_with_index do |(rx, ry, rw, rh, _), idx|
        return idx if x >= rx && x <= rx + rw && y >= ry && y <= ry + rh
      end
      nil
    end

    def palette=(@palette : Palette) : Nil
      @revision &+= 1
    end

    def update(groups : Array(TopologyGroup)) : Nil
      @groups = groups
      if @auto_height
        target_h = if groups.empty?
                     136_f32
                   else
                     cols = {groups.size, 3}.min
                     rows = (groups.size + cols - 1) // cols
                     58_f32 + rows.to_f32 * @row_height + (rows - 1).to_f32 * 12_f32
                   end
        if target_h != @current_height
          @current_height = target_h
          @entity << Style.new(
            layout: L::Style.new(grow: 1_f32, min_width: 260_f32, height: L::Length.points(target_h), shrink: 0_f32),
            clip: true
          )
        end
      end
      @revision &+= 1
    end

    private def paint(canvas : Graphics::Recorder, width : Float32, height : Float32) : Nil
      @cache.draw(canvas, @revision, width, height) do |rec|
        paint_uncached(rec, width, height)
      end
    end

    private def paint_uncached(canvas : Graphics::Recorder, width : Float32, height : Float32) : Nil
      @group_rects.clear
      @stepper_rects.clear
      w = width.to_f64
      h = height.to_f64
      return unless w > 24 && h > 24

      PaintHelpers.paint_card(canvas, width, height, @palette)
      PaintHelpers.paint_text(canvas, @title, 16.0, 14.0, w * 0.55, @family, 12.5_f32, @palette.text)
      if @on_select && !@groups.empty?
        hint = @on_adjust ? "Click card to inspect · −/+ to resize" : "Click card to inspect"
        PaintHelpers.paint_text_right(canvas, hint, w - 16.0, 16.0, @mono, 9.5_f32, @palette.muted)
      end

      if @groups.empty?
        PaintHelpers.paint_text(canvas, @empty_message, 16.0, h * 0.50, w - 32.0, @family, 11.0_f32, @palette.muted)
        return
      end

      pad = 16.0
      gap = 12.0
      top = 42.0
      avail_w = w - pad * 2.0
      avail_h = h - top - pad
      cols = {@groups.size, 3}.min
      rows = (@groups.size + cols - 1) // cols
      card_w = (avail_w - gap * (cols - 1)) / cols.to_f64
      card_h = (avail_h - gap * (rows - 1)) / rows.to_f64

      @groups.each_with_index do |grp, idx|
        cx = pad + (idx % cols).to_f64 * (card_w + gap)
        cy = top + (idx // cols).to_f64 * (card_h + gap)
        @group_rects << {cx, cy, card_w, card_h, grp}
        hovered = (@hover_group == idx) && (!@on_select.nil? || !@on_adjust.nil?)
        paint_group(canvas, cx, cy, card_w, card_h, grp, hovered)
      end
    end

    private def paint_group(canvas : Graphics::Recorder, x : Float64, y : Float64, w : Float64, h : Float64, grp : TopologyGroup, hovered : Bool) : Nil
      PaintHelpers.fill_rect(canvas, x, y, w, h, hovered ? @palette.surface_inner.with_alpha(1.0_f32) : @palette.surface_inner)
      if hovered
        PaintHelpers.fill_rect(canvas, x, y, w, h, grp.accent.with_alpha(0.06_f32))
      end
      PaintHelpers.stroke_rect(canvas, x, y, w, h, grp.accent.with_alpha(hovered ? 0.95_f32 : 0.48_f32), hovered ? 1.5 : 1.1)

      # Reserve right-side space for optional stepper [−] val [+] and inspect chevron ›
      right_x = x + w - 10.0
      if @on_select
        PaintHelpers.paint_text_right(canvas, "›", right_x, y + 6.5, @family, 14.0_f32, hovered ? @palette.text : @palette.muted)
        right_x -= 14.0
      end

      if (stepper = grp.stepper_label) && @on_adjust && w > 210.0
        btn_w = 19.0
        btn_h = 18.0
        val_w = {PaintHelpers.measure_width(stepper, @mono, 9.5_f32).to_f64 + 10.0, 22.0}.max
        box_w = btn_w * 2.0 + val_w + 4.0
        bx = right_x - box_w
        by = y + 6.5

        PaintHelpers.fill_rect(canvas, bx, by, box_w, btn_h, @palette.surface)
        PaintHelpers.stroke_rect(canvas, bx, by, box_w, btn_h, @palette.border, 1.0)

        minus_idx = @stepper_rects.size
        @stepper_rects << {bx, by, btn_w, btn_h, grp, -1}
        minus_hov = (@hover_stepper == minus_idx)
        if minus_hov
          PaintHelpers.fill_rect(canvas, bx + 1.0, by + 1.0, btn_w - 1.0, btn_h - 2.0, @palette.cyan.with_alpha(0.22_f32))
        end
        PaintHelpers.paint_text_centered(canvas, "−", bx + btn_w * 0.5, by + 1.5, @family, 11.5_f32, minus_hov ? @palette.cyan : @palette.text)

        PaintHelpers.paint_text_centered(canvas, stepper, bx + btn_w + 2.0 + val_w * 0.5, by + 2.5, @mono, 9.5_f32, @palette.cyan)

        plus_x = bx + btn_w + val_w + 4.0
        plus_idx = @stepper_rects.size
        @stepper_rects << {plus_x, by, btn_w, btn_h, grp, 1}
        plus_hov = (@hover_stepper == plus_idx)
        if plus_hov
          PaintHelpers.fill_rect(canvas, plus_x, by + 1.0, btn_w - 1.0, btn_h - 2.0, @palette.cyan.with_alpha(0.22_f32))
        end
        PaintHelpers.paint_text_centered(canvas, "+", plus_x + btn_w * 0.5, by + 1.5, @family, 11.5_f32, plus_hov ? @palette.cyan : @palette.text)

        right_x = bx - 8.0
      end

      # Title + kind badge cleanly constrained to left of right_x
      badge_w = PaintHelpers.measure_width(grp.badge, @mono, 9.0_f32).to_f64 + 12.0
      avail_left = {right_x - (x + 10.0), 40.0}.max
      title_max_w = {avail_left - badge_w - 8.0, 56.0}.max
      disp_title = grp.title
      if PaintHelpers.measure_width(disp_title, @mono, 11.5_f32).to_f64 > title_max_w && disp_title.size > 4
        max_chars = (title_max_w / 7.2).to_i.clamp(4, disp_title.size)
        disp_title = "#{disp_title[0, max_chars - 1]}…" if max_chars < disp_title.size
      end
      tw = PaintHelpers.paint_text(canvas, disp_title, x + 10.0, y + 8.5, title_max_w, @mono, 11.5_f32, @palette.text)

      pill_x = x + 16.0 + tw
      if pill_x + badge_w <= right_x + 2.0
        PaintHelpers.fill_rect(canvas, pill_x, y + 7.5, badge_w, 15.0, grp.accent.with_alpha(0.18_f32))
        PaintHelpers.stroke_rect(canvas, pill_x, y + 7.5, badge_w, 15.0, grp.accent.with_alpha(0.65_f32), 1.0)
        PaintHelpers.paint_text(canvas, grp.badge, pill_x + 6.0, y + 9.0, badge_w, @mono, 9.0_f32, grp.accent)
      end

      PaintHelpers.paint_text(canvas, grp.summary, x + 10.0, y + 28.0, w - 20.0, @mono, 9.5_f32, @palette.muted)

      sy = y + 48.0
      max_nodes = ((h - 54.0) / 20.0).to_i32.clamp(1, 8)
      grp.nodes.first(max_nodes).each do |node|
        PaintHelpers.fill_circle(canvas, x + 15.0, sy + 6.0, 3.8, node.status_color)
        sname = node.name.size > 16 ? "#{node.name[0, 15]}…" : node.name
        PaintHelpers.paint_text(canvas, sname, x + 24.0, sy, w * 0.45, @mono, 9.5_f32, @palette.text)

        bar_w = 50.0
        bar_x = x + w - 92.0
        if bar_x > x + 90.0
          PaintHelpers.fill_rect(canvas, bar_x, sy + 2.5, bar_w, 8.0, @palette.surface)
          frac = node.metric_fraction.clamp(0.0, 1.0)
          if frac > 0.0
            PaintHelpers.fill_rect(canvas, bar_x, sy + 2.5, {bar_w * frac, 3.0}.max, 8.0, node.status_color)
          end
        end
        unless node.metric_label.empty?
          PaintHelpers.paint_text_right(canvas, node.metric_label, x + w - 10.0, sy, @mono, 9.0_f32, @palette.muted)
        end
        sy += 20.0
      end
    end
  end
end
