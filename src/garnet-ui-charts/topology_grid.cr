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

  # Frosted-glass multi-card topology canvas rendering execution context cards with
  # ambient accent washes, luminous status halos, rounded pill queue gauges,
  # hover focus dimming, inline glass `− / +` steppers, and `HoverPopover` tooltips.
  class TopologyGrid
    getter entity : Entity
    property title : String
    property empty_message : String
    getter palette : Palette

    @family : Text::FontFamily
    @sans : Text::FontFamily
    @mono : Text::FontFamily
    @groups = [] of TopologyGroup
    @group_rects = [] of Tuple(Float64, Float64, Float64, Float64, TopologyGroup)
    @stepper_rects = [] of Tuple(Float64, Float64, Float64, Float64, TopologyGroup, Int32)
    @node_rects = [] of Tuple(Float64, Float64, Float64, Float64, TopologyGroup, TopologyNode)
    @hover_group : Int32? = nil
    @hover_stepper : Int32? = nil
    @hover_node : Int32? = nil
    @on_select : (TopologyGroup -> Nil)? = nil
    @on_adjust : (TopologyGroup, Int32 -> Nil)? = nil
    @auto_height : Bool
    @framed : Bool
    @row_height : Float32
    @current_height : Float32
    @revision : UInt64 = 1_u64
    @cache = PaintHelpers::DrawingCache.new

    def initialize(
      @title : String,
      @family : Text::FontFamily,
      *,
      sans : Text::FontFamily? = nil,
      mono : Text::FontFamily? = nil,
      @empty_message : String = "No topology groups reported.",
      @palette : Palette = Palette.dark,
      height : Float32 = 260_f32,
      @auto_height : Bool = false,
      @framed : Bool = true,
      @row_height : Float32 = 152_f32,
      test_id : String? = nil,
    )
      @sans = sans || @family
      @mono = mono || @family
      @current_height = height
      @entity = Widgets.panel(Style.new(
        layout: L::Style.new(grow: 1_f32, min_width: 260_f32, height: L::Length.points(height), shrink: 0_f32),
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
          hs = stepper_index_at(px, py)
          hg = group_index_at(px, py)
          hn = hs ? nil : node_index_at(px, py)
          if hs != @hover_stepper || hg != @hover_group || hn != @hover_node
            @hover_stepper = hs
            @hover_group = hg
            @hover_node = hn
            @revision &+= 1
          end
        end
      end
      state.on(:hover_leave) do |_ev|
        if @hover_stepper || @hover_group || @hover_node
          @hover_stepper = nil
          @hover_group = nil
          @hover_node = nil
          @revision &+= 1
        end
      end
      state.on(:click) do |event|
        handle_click(event)
      end
    end

    private def handle_click(event) : Nil
      if pt = event.local_position
        px = pt[0].to_f64
        py = pt[1].to_f64
        if (adj_cb = @on_adjust) && (sidx = stepper_index_at(px, py))
          _, _, _, _, adj_grp, delta = @stepper_rects[sidx]
          event.defer { adj_cb.call(adj_grp, delta); nil }
        elsif (sel_cb = @on_select) && (gidx = group_index_at(px, py))
          sel_grp = @group_rects[gidx][4]
          event.defer { sel_cb.call(sel_grp); nil }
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

    private def node_index_at(x : Float64, y : Float64) : Int32?
      @node_rects.each_with_index do |(rx, ry, rw, rh, _, _), idx|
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
                     @framed ? 136_f32 : 96_f32
                   else
                     cols = {groups.size, 3}.min
                     rows = (groups.size + cols - 1) // cols
                     grid_gap = @framed ? 12_f32 : 14_f32
                     chrome_h = @framed ? 58_f32 : 0_f32
                     chrome_h + rows.to_f32 * @row_height + (rows - 1).to_f32 * grid_gap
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
      @node_rects.clear
      w = width.to_f64
      h = height.to_f64
      return unless w > 24 && h > 24

      shadow = PaintHelpers.text_shadow_color(@palette)
      dark = @palette.surface.red < 0.2_f32

      paint_frame(canvas, width, height, w, shadow)

      if @groups.empty?
        unless @framed
          PaintHelpers.paint_card_fill(canvas, width, height, @palette, radius: 10_f32)
          PaintHelpers.paint_card_border(canvas, width, height, @palette.border, radius: 10_f32)
        end
        PaintHelpers.paint_text_centered_shadowed(canvas, @empty_message, w * 0.5, h * 0.48, @family, 11.0_f32, @palette.muted, shadow)
        return
      end

      pad, gap, top, cols, card_w, card_h = grid_layout(w, h)
      has_focus = !@hover_group.nil? && (!@on_select.nil? || !@on_adjust.nil?)

      @groups.each_with_index do |grp, idx|
        cx = pad + (idx % cols).to_f64 * (card_w + gap)
        cy = top + (idx // cols).to_f64 * (card_h + gap)
        @group_rects << {cx, cy, card_w, card_h, grp}
        hovered = (@hover_group == idx) && (!@on_select.nil? || !@on_adjust.nil?)
        dimmed = has_focus && !hovered
        paint_group(canvas, cx, cy, card_w, card_h, grp, hovered, dimmed, dark, shadow)
      end

      paint_grid_tip(canvas, w, h)
    end

    private def grid_layout(w, h)
      pad = @framed ? 14.0 : 0.0
      gap = @framed ? 12.0 : 14.0
      top = @framed ? 40.0 : 0.0
      avail_w = w - pad * 2.0
      avail_h = h - top - pad
      cols = {@groups.size, 3}.min
      rows = (@groups.size + cols - 1) // cols
      card_w = (avail_w - gap * (cols - 1)) / cols.to_f64
      card_h = (avail_h - gap * (rows - 1)) / rows.to_f64
      {pad, gap, top, cols, card_w, card_h}
    end

    private def paint_grid_tip(canvas, w, h) : Nil
      # Floating HoverPopover tooltips for steppers & scheduler worker rows
      if (hs = @hover_stepper) && hs < @stepper_rects.size
        sx, sy, sw, sh, grp, delta = @stepper_rects[hs]
        action_title = delta < 0 ? "Shrink #{grp.title}" : "Expand #{grp.title}"
        desc = delta < 0 ? "Remove 1 worker thread from this Parallel context. In-flight fibers drain cleanly before stopping." : "Add 1 worker thread to this Parallel context live."
        HoverPopover.paint_on_canvas(
          canvas,
          sx + sw * 0.5, sy + sh,
          4.0, 4.0, w - 4.0, h - 4.0,
          title: action_title,
          accent: @palette.cyan,
          palette: @palette,
          sans: @sans,
          bold: @family,
          mono: @mono,
          subtitle: grp.stepper_label.try { |v| "#{v} thr" },
          description: desc,
          min_width: 210.0,
          max_width: 260.0,
          prefer_below: true,
        )
      elsif (hn = @hover_node) && hn < @node_rects.size
        nx, ny, nw, nh, grp, node = @node_rects[hn]
        q_val = node.metric_label.empty? ? "0" : node.metric_label.lchop("q:")
        HoverPopover.paint_on_canvas(
          canvas,
          nx + nw * 0.5, ny + nh,
          4.0, 4.0, w - 4.0, h - 4.0,
          title: node.name,
          accent: node.status_color,
          palette: @palette,
          sans: @sans,
          bold: @family,
          mono: @mono,
          subtitle: grp.badge,
          rows: [
            HoverRow.new(grp.accent, "Context", grp.title),
            HoverRow.new(node.status_color, "Runnable Queue", q_val),
          ],
          footer: @on_select ? "Click card to inspect #{grp.title}" : nil,
          min_width: 190.0,
          max_width: 250.0,
          prefer_below: true,
        )
      end
    end

    private def paint_frame(canvas, width, height, w, shadow) : Nil
      if @framed
        PaintHelpers.paint_card_fill(canvas, width, height, @palette, radius: 10_f32)
        PaintHelpers.paint_card_border(canvas, width, height, @palette.border, radius: 10_f32)

        PaintHelpers.paint_text_shadowed(canvas, @title, 14.0, 12.0, w * 0.55, @family, 12.5_f32, @palette.text, shadow)
        if @on_select && !@groups.empty?
          hint = @on_adjust ? "Click card to inspect · −/+ to resize" : "Click card to inspect"
          PaintHelpers.paint_text_right_shadowed(canvas, hint, w - 14.0, 13.5, @mono, 9.5_f32, @palette.muted, shadow)
        end
      end
    end

    private def paint_group(
      canvas : Graphics::Recorder,
      x : Float64,
      y : Float64,
      w : Float64,
      h : Float64,
      grp : TopologyGroup,
      hovered : Bool,
      dimmed : Bool,
      dark : Bool,
      shadow : Garnet::Color,
    ) : Nil
      card_radius = @framed ? 8_f32 : 10_f32
      paint_group_surface(canvas, x, y, w, h, grp, hovered, dark, card_radius)
      well_bg = @framed ? @palette.surface.with_alpha(dark ? 0.78_f32 : 0.92_f32) : @palette.surface_inner.with_alpha(dark ? 0.82_f32 : 0.92_f32)

      right_x = paint_stepper(canvas, x, y, w, grp, hovered, shadow, well_bg)

      paint_group_header(canvas, x, y, grp, shadow, right_x)

      # Summary strip + hairline divider
      PaintHelpers.paint_text_shadowed(canvas, grp.summary, x + 11.0, y + 30.0, w - 22.0, @mono, 9.5_f32, @palette.muted, shadow)
      PaintHelpers.fill_rect(canvas, x + 11.0, y + 46.0, w - 22.0, 1.0, @palette.border.with_alpha(0.60_f32))

      paint_workers(canvas, x, y, w, h, grp, shadow, well_bg)

      # Soft hover focus dimming on non-hovered sibling cards
      if dimmed
        veil = dark ? Palette.rgba(0x0b0f17, 0.28_f32) : Palette.rgba(0xf1f5f9, 0.34_f32)
        PaintHelpers.fill_rounded_rect(canvas, x, y, w, h, veil, radius: card_radius)
      end
    end

    private def paint_workers(canvas, x, y, w, h, grp, shadow, well_bg) : Nil
      # Scheduler worker rows with luminous status halos & rounded glass queue gauges
      sy = y + 52.0
      row_h = 19.0
      max_nodes = ((h - 58.0) / row_h).to_i32.clamp(1, 8)
      grp.nodes.first(max_nodes).each do |node|
        nidx = @node_rects.size
        @node_rects << {x + 6.0, sy - 2.0, w - 12.0, row_h, grp, node}
        node_hov = (@hover_node == nidx)
        if node_hov
          PaintHelpers.fill_rounded_rect(canvas, x + 7.0, sy - 2.0, w - 14.0, row_h - 1.0, node.status_color.with_alpha(0.12_f32), radius: 5_f32)
        end

        PaintHelpers.fill_circle(canvas, x + 16.0, sy + 6.5, 5.6, node.status_color.with_alpha(0.22_f32))
        PaintHelpers.fill_circle(canvas, x + 16.0, sy + 6.5, 3.2, node.status_color)

        sname = node.name.size > 16 ? "#{node.name[0, 15]}…" : node.name
        PaintHelpers.paint_text_shadowed(canvas, sname, x + 26.0, sy + 0.5, w * 0.45, @mono, 9.5_f32, @palette.text, shadow)

        bar_w = 54.0
        bar_x = x + w - 94.0
        if bar_x > x + 94.0
          track_y = sy + 3.5
          track_h = 6.0
          PaintHelpers.fill_rounded_rect(canvas, bar_x, track_y, bar_w, track_h, well_bg, radius: 3_f32)
          PaintHelpers.stroke_rounded_rect(canvas, bar_x, track_y, bar_w, track_h, @palette.border.with_alpha(0.55_f32), radius: 3_f32)
          frac = node.metric_fraction.clamp(0.0, 1.0)
          if frac > 0.0
            fw = {bar_w * frac, 5.0}.max
            g = Graphics::LinearGradient.new(
              0_f32, 0_f32, fw.to_f32, 0_f32,
              [
                Graphics::GradientStop.new(0.0_f32, node.status_color.with_alpha(0.95_f32)),
                Graphics::GradientStop.new(1.0_f32, node.status_color.with_alpha(0.58_f32)),
              ]
            )
            PaintHelpers.fill_rounded_rect_gradient(canvas, bar_x, track_y, fw, track_h, g, radius: 3_f32)
          end
        end
        unless node.metric_label.empty?
          PaintHelpers.paint_text_right_shadowed(canvas, node.metric_label, x + w - 11.0, sy + 0.5, @mono, 9.0_f32, node_hov ? @palette.text : @palette.muted, shadow)
        end
        sy += row_h
      end
    end

    private def paint_group_header(canvas, x, y, grp, shadow, right_x) : Nil
      # Header: 7px glowing accent dot + context title + rounded frosted kind badge
      PaintHelpers.fill_circle(canvas, x + 14.5, y + 16.5, 6.0, grp.accent.with_alpha(0.16_f32))
      PaintHelpers.fill_circle(canvas, x + 14.5, y + 16.5, 3.5, grp.accent)

      title_x = x + 24.0
      badge_w = PaintHelpers.measure_width(grp.badge, @mono, 9.0_f32).to_f64 + 12.0
      avail_left = {right_x - title_x, 40.0}.max
      title_max_w = {avail_left - badge_w - 8.0, 48.0}.max
      disp_title = grp.title
      if PaintHelpers.measure_width(disp_title, @mono, 11.5_f32).to_f64 > title_max_w && disp_title.size > 4
        max_chars = (title_max_w / 7.2).to_i.clamp(4, disp_title.size)
        disp_title = "#{disp_title[0, max_chars - 1]}…" if max_chars < disp_title.size
      end
      tw = PaintHelpers.paint_text_shadowed(canvas, disp_title, title_x, y + 9.5, title_max_w, @mono, 11.5_f32, @palette.text, shadow)

      pill_x = title_x + tw + 7.0
      if pill_x + badge_w <= right_x + 2.0
        PaintHelpers.fill_rounded_rect(canvas, pill_x, y + 8.5, badge_w, 16.0, grp.accent.with_alpha(0.14_f32), radius: 5_f32)
        PaintHelpers.stroke_rounded_rect(canvas, pill_x, y + 8.5, badge_w, 16.0, grp.accent.with_alpha(0.45_f32), radius: 5_f32)
        PaintHelpers.paint_text_shadowed(canvas, grp.badge, pill_x + 6.0, y + 10.0, badge_w, @mono, 9.0_f32, grp.accent, shadow)
      end
    end

    private def paint_stepper(canvas, x, y, w, grp, hovered, shadow, well_bg)
      # Reserve right-side space for optional glass stepper [−] val [+] and inspect chevron ›
      right_x = x + w - 11.0
      if @on_select
        PaintHelpers.paint_text_right_shadowed(canvas, "›", right_x, y + 7.0, @family, 14.0_f32, hovered ? grp.accent : @palette.muted, shadow)
        right_x -= 13.0
      end

      if (stepper = grp.stepper_label) && @on_adjust && w > 210.0
        btn_w = 19.0
        btn_h = 19.0
        val_w = {PaintHelpers.measure_width(stepper, @mono, 9.5_f32).to_f64 + 10.0, 22.0}.max
        box_w = btn_w * 2.0 + val_w + 4.0
        bx = right_x - box_w
        by = y + 7.5

        PaintHelpers.fill_rounded_rect(canvas, bx, by, box_w, btn_h, well_bg, radius: 6_f32)
        PaintHelpers.stroke_rounded_rect(canvas, bx, by, box_w, btn_h, @palette.border, radius: 6_f32)

        minus_idx = @stepper_rects.size
        @stepper_rects << {bx, by, btn_w, btn_h, grp, -1}
        minus_hov = (@hover_stepper == minus_idx)
        if minus_hov
          PaintHelpers.fill_rounded_rect(canvas, bx + 1.0, by + 1.0, btn_w - 1.0, btn_h - 2.0, @palette.cyan.with_alpha(0.24_f32), radius: 5_f32)
        end
        PaintHelpers.paint_text_centered_shadowed(canvas, "−", bx + btn_w * 0.5, by + 2.0, @family, 11.5_f32, minus_hov ? @palette.cyan : @palette.text, shadow)

        PaintHelpers.fill_rect(canvas, bx + btn_w, by + 3.0, 1.0, btn_h - 6.0, @palette.border.with_alpha(0.65_f32))
        PaintHelpers.paint_text_centered_shadowed(canvas, stepper, bx + btn_w + 2.0 + val_w * 0.5, by + 3.0, @mono, 9.5_f32, @palette.cyan, shadow)

        plus_x = bx + btn_w + val_w + 4.0
        PaintHelpers.fill_rect(canvas, plus_x - 1.0, by + 3.0, 1.0, btn_h - 6.0, @palette.border.with_alpha(0.65_f32))
        plus_idx = @stepper_rects.size
        @stepper_rects << {plus_x, by, btn_w, btn_h, grp, 1}
        plus_hov = (@hover_stepper == plus_idx)
        if plus_hov
          PaintHelpers.fill_rounded_rect(canvas, plus_x, by + 1.0, btn_w - 1.0, btn_h - 2.0, @palette.cyan.with_alpha(0.24_f32), radius: 5_f32)
        end
        PaintHelpers.paint_text_centered_shadowed(canvas, "+", plus_x + btn_w * 0.5, by + 2.0, @family, 11.5_f32, plus_hov ? @palette.cyan : @palette.text, shadow)

        right_x = bx - 8.0
      end
      right_x
    end

    private def paint_group_surface(canvas, x, y, w, h, grp, hovered, dark, card_radius) : Nil
      # Rounded card base fill: top-level surface when unframed, translucent inner card when framed
      card_bg = if @framed
                  base_alpha = dark ? (hovered ? 0.86_f32 : 0.66_f32) : (hovered ? 0.98_f32 : 0.88_f32)
                  @palette.surface_inner.with_alpha(base_alpha)
                else
                  @palette.surface
                end
      PaintHelpers.fill_rounded_rect(canvas, x, y, w, h, card_bg, radius: card_radius)

      paint_accent_wash(canvas, x, y, w, h, grp, hovered, dark, card_radius)

      # Colored rounded glass rim: subtle accent tint at rest, luminous accent on hover
      rim = if hovered
              grp.accent.with_alpha(dark ? 0.78_f32 : 0.82_f32)
            elsif dark
              b = @palette.border
              t = 0.09_f32
              Garnet::Color.new(
                b.red + (grp.accent.red - b.red) * t,
                b.green + (grp.accent.green - b.green) * t,
                b.blue + (grp.accent.blue - b.blue) * t,
                1.0_f32
              )
            else
              grp.accent.with_alpha(0.32_f32)
            end
      PaintHelpers.stroke_rounded_rect(canvas, x, y, w, h, rim, radius: card_radius)
    end

    private def paint_accent_wash(canvas, x, y, w, h, grp, hovered, dark, card_radius) : Nil
      # Soft ambient top-down accent wash (luminous glass depth)
      top_wash = hovered ? (dark ? 0.20_f32 : 0.13_f32) : (dark ? 0.10_f32 : 0.06_f32)
      mid_wash = hovered ? (dark ? 0.05_f32 : 0.03_f32) : (dark ? 0.02_f32 : 0.01_f32)
      wash = Graphics::LinearGradient.new(
        0_f32, 0_f32, 0_f32, h.to_f32,
        [
          Graphics::GradientStop.new(0.0_f32, grp.accent.with_alpha(top_wash)),
          Graphics::GradientStop.new(0.45_f32, grp.accent.with_alpha(mid_wash)),
          Graphics::GradientStop.new(1.0_f32, grp.accent.with_alpha(0.0_f32)),
        ]
      )
      PaintHelpers.fill_rounded_rect_gradient(canvas, x, y, w, h, wash, radius: card_radius)
    end
  end
end
