require "garnet-ui"
require "./palette"

module Garnet::UI::Charts
  # One color-coded metric row inside a floating hover popover.
  record HoverRow,
    color : Garnet::Color?,
    label : String,
    value : String,
    line_swatch : Bool = false,
    muted : Bool = false

  # Structured floating tooltip payload emitted by chart/timeline canvases.
  record HoverTip,
    key : String,
    title : String,
    accent : Garnet::Color,
    lines : Array(String) = [] of String,
    x : Float32 = 0_f32,
    y : Float32 = 0_f32,
    subtitle : String? = nil,
    rows : Array(HoverRow) = [] of HoverRow,
    description : String? = nil

  # One item in a compact chart/timeline legend strip (with optional hover tooltip description).
  record LegendItem,
    label : String,
    color : Garnet::Color,
    line : Bool = false,
    description : String? = nil

  # Tracks hover state for interactive `LegendBar` items so callers can feed
  # `legend_hover.hover_tip` straight into `HoverPopover`.
  class LegendHoverState
    @hovered : LegendItem? = nil
    @hover_x : Float32 = 0_f32
    @hover_y : Float32 = 0_f32

    def hover_tip : HoverTip?
      item = @hovered || return
      desc = item.description
      return if !desc || desc.empty?
      HoverTip.new(
        key: "legend:#{item.label}",
        title: item.label,
        accent: item.color,
        x: @hover_x,
        y: @hover_y,
        description: desc
      )
    end

    def enter(item : LegendItem, x : Float32, y : Float32) : Nil
      @hovered = item
      @hover_x = x
      @hover_y = y
    end

    def move(item : LegendItem, x : Float32, y : Float32) : Nil
      @hovered = item
      @hover_x = x
      @hover_y = y
    end

    def leave(item : LegendItem) : Nil
      @hovered = nil if @hovered == item
    end

    def clear : Nil
      @hovered = nil
    end
  end

  # Renders a compact, theme-aware horizontal legend strip (`TITLE ... [swatch] Series`).
  module LegendBar
    def self.populate(
      container : Garnet::Entity,
      title : String,
      items : Array(LegendItem),
      *,
      sans : Garnet::Text::FontFamily,
      bold : Garnet::Text::FontFamily? = nil,
      palette : Palette = Palette.dark,
      hover_state : LegendHoverState? = nil,
    ) : Nil
      container.children.to_a.each(&.kill!)
      title_font = bold || sans
      Garnet::UI.build(container, sans, text_size: 10_f32, text_color: palette.muted) do |gui|
        unless title.empty?
          gui.add(Garnet::UI::Widgets.label(
            Garnet::UI::Label.new(title, title_font, 9.5_f32, palette.muted),
            Garnet::UI::Style.new(layout: L::Style.new(shrink: 0_f32))
          ))
        end
        gui.add(Garnet::UI::Widgets.panel(Garnet::UI::Style.new(layout: L::Style.new(grow: 1_f32))))
        items.each do |item|
          item_row = gui.row(gap: 5_f32, padding: 2_f32, align: :center, shrink: 0_f32) do
            swatch = if item.line
                       Garnet::UI::Widgets.panel(Garnet::UI::Style.new(
                         layout: L::Style.new(width: L::Length.points(12_f32), height: L::Length.points(2_f32), shrink: 0_f32)
                       ))
                     else
                       Garnet::UI::Widgets.panel(Garnet::UI::Style.new(
                         layout: L::Style.new(width: L::Length.points(8_f32), height: L::Length.points(8_f32), shrink: 0_f32)
                       ))
                     end
            swatch << Garnet::UI::BoxStyle.new(fill: item.color, radius: item.line ? 1_f32 : 2_f32)
            gui.add(swatch)
            gui.add(Garnet::UI::Widgets.label(
              Garnet::UI::Label.new(item.label, sans, 10_f32, palette.muted),
              Garnet::UI::Style.new(layout: L::Style.new(shrink: 0_f32))
            ))
          end
          if (hs = hover_state) && item.description
            it = item
            inter = Garnet::UI::Interactive.new
            item_row << inter
            item_row << Garnet::UI::CursorHint.new(:hand)
            inter.state.on(:hover_enter) { |event| hs.enter(it, event.x, event.y) }
            inter.state.on(:pointer_move) { |event| hs.move(it, event.x, event.y) }
            inter.state.on(:hover_leave) { |_ev| hs.leave(it) }
          end
        end
      end
    end
  end

  # Reusable mouse-following floating hover popover supporting frosted glass
  # backdrop blur, color-coded key-value rows (`HoverRow`), wrapped descriptions,
  # and secondary text lines.
  module HoverPopover
    GLASS_BLUR = Graphics::BackdropBlur.new(7_f32)

    def self.glass_box(palette : Palette, *, radius : Float32 = 8_f32) : Garnet::UI::BoxStyle
      dark = palette.surface.red < 0.2_f32
      fill = palette.tooltip_bg.with_alpha(dark ? 0.78_f32 : 0.84_f32)
      Garnet::UI::BoxStyle.new(
        fill: fill,
        radius: radius,
        border: Garnet::UI::Border.new(1_f32, palette.border),
        backdrop_blur: GLASS_BLUR,
      )
    end

    def self.create(
      root : Garnet::Entity,
      *,
      box : Garnet::UI::BoxStyle? = nil,
      palette : Palette? = nil,
      z : Float32 = -4_f32,
      test_id : String? = nil,
    ) : Garnet::Entity
      popover = Garnet::UI::Widgets.panel(Garnet::UI::Style.new(
        layout: L::Style.new(direction: :column, gap: 3_f32, padding: 8_f32, absolute: true),
      ).with_display(false))
      popover << Garnet::Scene::Components::Z.new(z)
      resolved_box = box || (palette ? glass_box(palette) : Garnet::UI::BoxStyle.new(
        fill: :popover,
        radius: 8_f32,
        border: Garnet::UI::Border.new(1_f32, :border),
        backdrop_blur: GLASS_BLUR,
      ))
      popover << resolved_box
      popover << Garnet::UI::Semantics.new(:tooltip, "Hover Detail", test_id: test_id) if test_id
      root << popover
      popover
    end

    def self.populate(
      popover : Garnet::Entity,
      tip : HoverTip,
      *,
      sans : Garnet::Text::FontFamily,
      bold : Garnet::Text::FontFamily? = nil,
      mono : Garnet::Text::FontFamily? = nil,
      palette : Palette = Palette.dark,
      title_test_id : String? = nil,
    ) : Nil
      popover.children.to_a.each(&.kill!)
      title_font = bold || sans
      value_font = mono || sans
      shadow = PaintHelpers.text_shadow_color(palette)
      Garnet::UI.build(popover, sans, text_size: 11_f32, text_color: palette.text) do |gui|
        gui.row(gap: 6_f32, align: :center, shrink: 0_f32) do
          dot = Garnet::UI::Widgets.panel(Garnet::UI::Style.new(
            layout: L::Style.new(width: L::Length.points(7_f32), height: L::Length.points(7_f32), shrink: 0_f32)
          ))
          dot << Garnet::UI::BoxStyle.new(fill: tip.accent, radius: 999_f32)
          gui.add(dot)
          title_lbl = Garnet::UI::Widgets.label(
            Garnet::UI::Label.new(tip.title, title_font, 11.5_f32, palette.text, shadow: shadow),
            Garnet::UI::Style.new(layout: L::Style.new(shrink: 0_f32))
          )
          title_lbl << Garnet::UI::Semantics.new(:text, tip.title, test_id: title_test_id) if title_test_id
          gui.add(title_lbl)
          if sub = tip.subtitle
            gui.add(Garnet::UI::Widgets.panel(Garnet::UI::Style.new(layout: L::Style.new(grow: 1_f32, min_width: L::Length.points(10_f32)))))
            gui.add(Garnet::UI::Widgets.label(
              Garnet::UI::Label.new(sub, value_font, 9.5_f32, palette.muted, shadow: shadow),
              Garnet::UI::Style.new(layout: L::Style.new(shrink: 0_f32))
            ))
          end
        end

        unless tip.rows.empty?
          sep = Garnet::UI::Widgets.panel(Garnet::UI::Style.new(
            layout: L::Style.new(height: L::Length.points(1_f32), shrink: 0_f32, margin_top: 2_f32, margin_bottom: 2_f32)
          ))
          sep << Garnet::UI::BoxStyle.new(fill: palette.border)
          gui.add(sep)

          has_swatch_col = tip.rows.any? { |row| !row.color.nil? }
          swatch_col_w = tip.rows.any?(&.line_swatch) ? 11_f32 : 8_f32

          tip.rows.each do |row|
            gui.row(gap: 8_f32, align: :center, shrink: 0_f32, min_width: 220_f32) do
              add_swatch(gui, row, swatch_col_w, has_swatch_col)
              val_fg = row.muted ? palette.muted : palette.text
              key_fg = (row.muted || row.color.nil?) ? palette.muted : palette.text
              gui.add(Garnet::UI::Widgets.label(
                Garnet::UI::Label.new(row.label, sans, 10.5_f32, key_fg, shadow: shadow),
                Garnet::UI::Style.new(layout: L::Style.new(shrink: 0_f32))
              ))
              gui.add(Garnet::UI::Widgets.panel(Garnet::UI::Style.new(layout: L::Style.new(grow: 1_f32, min_width: L::Length.points(12_f32)))))
              gui.add(Garnet::UI::Widgets.label(
                Garnet::UI::Label.new(row.value, value_font, 10.5_f32, val_fg, shadow: shadow),
                Garnet::UI::Style.new(layout: L::Style.new(shrink: 0_f32))
              ))
            end
          end
        end

        if (desc = tip.description) && !desc.empty?
          sep = Garnet::UI::Widgets.panel(Garnet::UI::Style.new(
            layout: L::Style.new(height: L::Length.points(1_f32), shrink: 0_f32, margin_top: 2_f32, margin_bottom: 2_f32)
          ))
          sep << Garnet::UI::BoxStyle.new(fill: palette.border)
          gui.add(sep)
          gui.add(Garnet::UI::Widgets.label(
            Garnet::UI::Label.new(desc, sans, 10.5_f32, palette.muted, shadow: shadow),
            Garnet::UI::Style.new(layout: L::Style.new(max_width: L::Length.points(260_f32), shrink: 0_f32))
          ))
        end

        lines = tip.lines
        lines.each do |line|
          gui.add(Garnet::UI::Widgets.label(
            Garnet::UI::Label.new(line, value_font, 10_f32, palette.muted, shadow: shadow),
            Garnet::UI::Style.new(layout: L::Style.new(shrink: 0_f32))
          ))
        end
      end
    end

    private def self.add_swatch(gui, row, swatch_col_w, has_swatch_col) : Nil
      if has_swatch_col
        if col = row.color
          slot = Garnet::UI::Widgets.panel(Garnet::UI::Style.new(
            layout: L::Style.new(
              direction: :row,
              justify: :center,
              align: :center,
              width: L::Length.points(swatch_col_w),
              height: L::Length.points(10_f32),
              shrink: 0_f32
            )
          ))
          swatch = if row.line_swatch
                     Garnet::UI::Widgets.panel(Garnet::UI::Style.new(
                       layout: L::Style.new(width: L::Length.points(11_f32), height: L::Length.points(2_f32), shrink: 0_f32)
                     ))
                   else
                     Garnet::UI::Widgets.panel(Garnet::UI::Style.new(
                       layout: L::Style.new(width: L::Length.points(8_f32), height: L::Length.points(8_f32), shrink: 0_f32)
                     ))
                   end
          swatch << Garnet::UI::BoxStyle.new(fill: col, radius: row.line_swatch ? 1_f32 : 2_f32)
          slot << swatch
          gui.add(slot)
        else
          gui.add(Garnet::UI::Widgets.panel(Garnet::UI::Style.new(
            layout: L::Style.new(width: L::Length.points(swatch_col_w), height: L::Length.points(1_f32), shrink: 0_f32)
          )))
        end
      end
    end

    def self.position(root : Garnet::Entity, tip : HoverTip, *, est_width : Float32 = 320_f32) : Tuple(Float32, Float32)
      root_rect = root[Garnet::UI::Bounds]?.try(&.rect)
      rx = root_rect ? (tip.x - root_rect.x) : tip.x
      ry = root_rect ? (tip.y - root_rect.y) : tip.y
      desc_h = tip.description ? 56_f32 : 0_f32
      est_h = 30_f32 + (tip.lines.size + tip.rows.size) * 18_f32 + desc_h
      max_w = root_rect ? root_rect.width : 1280_f32
      max_h = root_rect ? root_rect.height : 860_f32

      px = rx + 14_f32
      px = (rx - est_width - 14_f32).clamp(8_f32, {max_w - est_width - 8_f32, 8_f32}.max) if px + est_width > max_w - 8_f32
      py = ry + 14_f32
      py = (ry - est_h - 10_f32).clamp(8_f32, {max_h - est_h - 8_f32, 8_f32}.max) if py + est_h > max_h - 8_f32
      {px.clamp(8_f32, {max_w - 40_f32, 8_f32}.max), py.clamp(8_f32, {max_h - 40_f32, 8_f32}.max)}
    end

    # Paints a `HoverPopover`-identical frosted-glass tooltip directly on a chart canvas:
    # 7px accent dot + bold title + optional right-aligned mono subtitle, 1px hairline divider,
    # aligned color-coded key/value rows (`HoverRow`), optional wrapped description, and optional footer.
    def self.paint_on_canvas(
      canvas : Graphics::Recorder,
      anchor_x : Float64,
      anchor_y : Float64,
      bounds_l : Float64,
      bounds_t : Float64,
      bounds_r : Float64,
      bounds_b : Float64,
      *,
      title : String,
      accent : Garnet::Color,
      palette : Palette,
      sans : Garnet::Text::FontFamily,
      bold : Garnet::Text::FontFamily? = nil,
      mono : Garnet::Text::FontFamily? = nil,
      subtitle : String? = nil,
      rows : Array(HoverRow) = [] of HoverRow,
      description : String? = nil,
      footer : String? = nil,
      min_width : Float64 = 164.0,
      max_width : Float64 = 280.0,
      prefer_below : Bool = false,
    ) : Nil
      title_font = bold || sans
      value_font = mono || sans
      pad = 8.0
      avail_w = {bounds_r - bounds_l - 12.0, 100.0}.max
      eff_max_w = {max_width, avail_w}.min
      eff_min_w = {min_width, eff_max_w}.min

      has_swatch_col = rows.any? { |row| !row.color.nil? }
      swatch_col_w = rows.any?(&.line_swatch) ? 11.0 : 8.0
      swatch_offset = has_swatch_col ? (swatch_col_w + 8.0) : 0.0

      sub_w, has_desc, tip_w, inner_w = measure_tip_width(title, sans, subtitle, rows, description, footer, title_font, value_font, pad, eff_min_w, eff_max_w, swatch_offset)

      header_h, div_h, row_h, desc_h, has_footer, tip_h = measure_tip_height(sans, rows, description, footer, pad, has_desc, inner_w)

      tx, ty = position_tip(anchor_x, anchor_y, bounds_l, bounds_t, bounds_r, bounds_b, prefer_below, tip_w, tip_h)

      PaintHelpers.paint_glass_tooltip_box(canvas, tx, ty, tip_w, tip_h, palette, radius: 8_f32)
      shadow = PaintHelpers.text_shadow_color(palette)

      # Header: 7px accent dot + bold title + optional right-aligned mono subtitle
      y = ty + pad
      PaintHelpers.fill_circle(canvas, tx + pad + 3.5, y + 7.5, 3.5, accent)
      title_max_w = inner_w - 13.0 - (subtitle ? (sub_w + 10.0) : 0.0)
      PaintHelpers.paint_text_shadowed(canvas, title, tx + pad + 13.0, y, {title_max_w, 24.0}.max, title_font, 11.5_f32, palette.text, shadow)
      if sub = subtitle
        PaintHelpers.paint_text_right_shadowed(canvas, sub, tx + tip_w - pad, y + 1.5, value_font, 9.5_f32, palette.muted, shadow)
      end
      y += header_h

      y = paint_rows(canvas, palette, sans, rows, value_font, pad, has_swatch_col, swatch_col_w, swatch_offset, tip_w, inner_w, div_h, row_h, tx, shadow, y)

      # Wrapped description
      if has_desc && (desc = description)
        PaintHelpers.fill_rect(canvas, tx + pad, y + 3.0, inner_w, 1.0, palette.border)
        y += div_h
        PaintHelpers.paint_wrapped_text_shadowed(canvas, desc, tx + pad, y, inner_w.to_f32, sans, 10.5_f32, palette.muted, shadow)
        y += desc_h
      end

      # Subtle footer cue
      paint_footer(canvas, has_footer, footer, rows, has_desc, tx, pad, y, inner_w, palette, div_h, sans, shadow)
    end

    private def self.paint_footer(canvas, has_footer, footer, rows, has_desc, tx, pad, y, inner_w, palette, div_h, sans, shadow) : Nil
      if has_footer && (f = footer)
        if rows.empty? && !has_desc
          PaintHelpers.fill_rect(canvas, tx + pad, y + 3.0, inner_w, 1.0, palette.border)
          y += div_h
        else
          y += 4.0
        end
        PaintHelpers.paint_text_shadowed(canvas, f, tx + pad, y, inner_w, sans, 9.5_f32, palette.muted, shadow)
      end
    end

    private def self.paint_rows(canvas, palette, sans, rows, value_font, pad, has_swatch_col, swatch_col_w, swatch_offset, tip_w, inner_w, div_h, row_h, tx, shadow, y)
      # Key/value rows
      unless rows.empty?
        PaintHelpers.fill_rect(canvas, tx + pad, y + 3.0, inner_w, 1.0, palette.border)
        y += div_h
        rows.each do |row|
          if has_swatch_col
            if col = row.color
              if row.line_swatch
                PaintHelpers.fill_rect(canvas, tx + pad, y + 6.5, 11.0, 2.0, col)
              else
                sx = tx + pad + (swatch_col_w - 8.0) * 0.5
                PaintHelpers.fill_rect(canvas, sx, y + 3.5, 8.0, 8.0, col)
              end
            end
          end
          val_fg = row.muted ? palette.muted : palette.text
          key_fg = (row.muted || row.color.nil?) ? palette.muted : palette.text
          PaintHelpers.paint_text_shadowed(canvas, row.label, tx + pad + swatch_offset, y + 1.0, inner_w - swatch_offset - 20.0, sans, 10.5_f32, key_fg, shadow)
          PaintHelpers.paint_text_right_shadowed(canvas, row.value, tx + tip_w - pad, y + 1.0, value_font, 10.5_f32, val_fg, shadow)
          y += row_h
        end
      end
      y
    end

    private def self.position_tip(anchor_x, anchor_y, bounds_l, bounds_t, bounds_r, bounds_b, prefer_below, tip_w, tip_h)
      # Position inside bounds
      tx, ty = if prefer_below
                 px = (anchor_x - tip_w * 0.5).clamp(bounds_l + 6.0, {bounds_r - tip_w - 6.0, bounds_l + 6.0}.max)
                 py = anchor_y + 6.0
                 if py + tip_h > bounds_b - 6.0
                   py = (anchor_y - tip_h - 6.0).clamp(bounds_t + 4.0, {bounds_b - tip_h - 6.0, bounds_t + 4.0}.max)
                 end
                 {px, py}
               else
                 px = anchor_x + 12.0
                 if px + tip_w > bounds_r - 6.0
                   px = anchor_x - tip_w - 12.0
                 end
                 px = px.clamp(bounds_l + 6.0, {bounds_r - tip_w - 6.0, bounds_l + 6.0}.max)
                 py = anchor_y.clamp(bounds_t + 4.0, {bounds_b - tip_h - 6.0, bounds_t + 4.0}.max)
                 {px, py}
               end
      {tx, ty}
    end

    private def self.measure_tip_height(sans, rows, description, footer, pad, has_desc, inner_w)
      header_h = 15.0
      div_h = 7.0
      row_h = 16.0
      desc_h = 0.0
      if has_desc && (desc = description)
        _dw, dh = PaintHelpers.measure_wrapped(desc, inner_w.to_f32, sans, 10.5_f32)
        desc_h = dh.to_f64
      end
      has_footer = !!(footer && !footer.empty?)
      footer_h = has_footer ? 14.0 : 0.0

      tip_h = pad + header_h
      if !rows.empty?
        tip_h += div_h + rows.size * row_h
      end
      if has_desc
        tip_h += div_h + desc_h
      end
      if has_footer
        tip_h += (rows.empty? && !has_desc ? div_h : 4.0) + footer_h
      end
      tip_h += pad
      {header_h, div_h, row_h, desc_h, has_footer, tip_h}
    end

    private def self.measure_tip_width(title, sans, subtitle, rows, description, footer, title_font, value_font, pad, eff_min_w, eff_max_w, swatch_offset)
      # Measure required inner width
      title_w = PaintHelpers.measure_width(title, title_font, 11.5_f32).to_f64
      sub_w = subtitle ? PaintHelpers.measure_width(subtitle, value_font, 9.5_f32).to_f64 : 0.0
      needed_inner = 13.0 + title_w + (subtitle ? (12.0 + sub_w) : 0.0)

      rows.each do |row|
        kw = PaintHelpers.measure_width(row.label, sans, 10.5_f32).to_f64
        vw = PaintHelpers.measure_width(row.value, value_font, 10.5_f32).to_f64
        rw = swatch_offset + kw + 16.0 + vw
        needed_inner = rw if rw > needed_inner
      end

      if (f = footer) && !f.empty?
        fw = PaintHelpers.measure_width(f, sans, 9.5_f32).to_f64
        needed_inner = fw if fw > needed_inner
      end

      has_desc = !!(description && !description.empty?)
      if has_desc
        needed_inner = {needed_inner, {248.0, eff_max_w - pad * 2.0}.min}.max
      end

      tip_w = (needed_inner + pad * 2.0).clamp(eff_min_w, eff_max_w)
      inner_w = tip_w - pad * 2.0
      {sub_w, has_desc, tip_w, inner_w}
    end
  end
end
