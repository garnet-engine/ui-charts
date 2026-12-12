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
    rows : Array(HoverRow) = [] of HoverRow

  # One item in a compact chart/timeline legend strip.
  record LegendItem,
    label : String,
    color : Garnet::Color,
    line : Bool = false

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
          gui.row(gap: 5_f32, align: :center, shrink: 0_f32) do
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
        end
      end
    end
  end

  # Reusable mouse-following floating hover popover supporting both color-coded
  # key-value rows (`HoverRow`) and secondary text lines.
  module HoverPopover
    def self.create(
      root : Garnet::Entity,
      *,
      box : Garnet::UI::BoxStyle? = nil,
      z : Float32 = -4_f32,
      test_id : String? = nil,
    ) : Garnet::Entity
      popover = Garnet::UI::Widgets.panel(Garnet::UI::Style.new(
        layout: L::Style.new(direction: :column, gap: 3_f32, padding: 8_f32, absolute: true),
      ).with_display(false))
      popover << Garnet::Scene::Components::Z.new(z)
      popover << (box || Garnet::UI::BoxStyle.new(fill: :popover, radius: 7_f32, border: Garnet::UI::Border.new(1_f32, :border)))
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
      Garnet::UI.build(popover, sans, text_size: 11_f32, text_color: palette.text) do |gui|
        gui.row(gap: 6_f32, align: :center, shrink: 0_f32) do
          dot = Garnet::UI::Widgets.panel(Garnet::UI::Style.new(
            layout: L::Style.new(width: L::Length.points(7_f32), height: L::Length.points(7_f32), shrink: 0_f32)
          ))
          dot << Garnet::UI::BoxStyle.new(fill: tip.accent, radius: 999_f32)
          gui.add(dot)
          title_lbl = Garnet::UI::Widgets.label(
            Garnet::UI::Label.new(tip.title, title_font, 11.5_f32, palette.text),
            Garnet::UI::Style.new(layout: L::Style.new(shrink: 0_f32))
          )
          title_lbl << Garnet::UI::Semantics.new(:text, tip.title, test_id: title_test_id) if title_test_id
          gui.add(title_lbl)
          if sub = tip.subtitle
            gui.add(Garnet::UI::Widgets.panel(Garnet::UI::Style.new(layout: L::Style.new(grow: 1_f32, min_width: L::Length.points(10_f32)))))
            gui.add(Garnet::UI::Widgets.label(
              Garnet::UI::Label.new(sub, value_font, 9.5_f32, palette.muted),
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

          has_swatch_col = tip.rows.any? { |r| !r.color.nil? }
          swatch_col_w = tip.rows.any?(&.line_swatch) ? 11_f32 : 8_f32

          tip.rows.each do |row|
            gui.row(gap: 8_f32, align: :center, shrink: 0_f32, min_width: 220_f32) do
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
              val_fg = row.muted ? palette.muted : palette.text
              key_fg = (row.muted || row.color.nil?) ? palette.muted : palette.text
              gui.add(Garnet::UI::Widgets.label(
                Garnet::UI::Label.new(row.label, sans, 10.5_f32, key_fg),
                Garnet::UI::Style.new(layout: L::Style.new(shrink: 0_f32))
              ))
              gui.add(Garnet::UI::Widgets.panel(Garnet::UI::Style.new(layout: L::Style.new(grow: 1_f32, min_width: L::Length.points(12_f32)))))
              gui.add(Garnet::UI::Widgets.label(
                Garnet::UI::Label.new(row.value, value_font, 10.5_f32, val_fg),
                Garnet::UI::Style.new(layout: L::Style.new(shrink: 0_f32))
              ))
            end
          end
        end

        tip.lines.each do |line|
          gui.add(Garnet::UI::Widgets.label(
            Garnet::UI::Label.new(line, value_font, 10_f32, palette.muted),
            Garnet::UI::Style.new(layout: L::Style.new(shrink: 0_f32))
          ))
        end
      end
    end

    def self.position(root : Garnet::Entity, tip : HoverTip, *, est_width : Float32 = 320_f32) : Tuple(Float32, Float32)
      root_rect = root[Garnet::UI::Bounds]?.try(&.rect)
      rx = root_rect ? (tip.x - root_rect.x) : tip.x
      ry = root_rect ? (tip.y - root_rect.y) : tip.y
      est_h = 30_f32 + (tip.lines.size + tip.rows.size) * 18_f32
      max_w = root_rect ? root_rect.width : 1280_f32
      max_h = root_rect ? root_rect.height : 860_f32

      px = rx + 14_f32
      px = (rx - est_width - 14_f32).clamp(8_f32, {max_w - est_width - 8_f32, 8_f32}.max) if px + est_width > max_w - 8_f32
      py = ry + 14_f32
      py = (ry - est_h - 10_f32).clamp(8_f32, {max_h - est_h - 8_f32, 8_f32}.max) if py + est_h > max_h - 8_f32
      {px.clamp(8_f32, {max_w - 40_f32, 8_f32}.max), py.clamp(8_f32, {max_h - 40_f32, 8_f32}.max)}
    end
  end
end
