require "garnet-ui"
require "./palette"

module Garnet::UI::Charts
  # Column definition for a sortable pinned-header table.
  record TableColumn,
    title : String,
    width : Float32? = nil,
    sortable : Bool = true,
    default_desc : Bool = false,
    grow : Bool = false

  # Reusable sortable pinned-header bar + scrollable rows container helper.
  # Keeps column headers pinned above the scroll view so only value rows scroll,
  # using hardware scissor clipping (`rounded_clip: false`).
  module PinnedTable
    # Builds a single pinned, clickable sortable header row inside `container`.
    def self.populate_header(
      container : Garnet::Entity,
      columns : Array(TableColumn),
      *,
      sort_col : Int32,
      sort_asc : Bool,
      font : Garnet::Text::FontFamily,
      palette : Palette = Palette.dark,
      inset_x : Float32 = 8_f32,
      row_padding : Float32 = 3_f32,
      gap : Float32 = 6_f32,
      &on_click : Int32 -> Nil
    ) : Nil
      container.children.to_a.each(&.kill!)
      Garnet::UI.build(container, font, text_size: 10.5_f32, text_color: palette.muted) do |gui|
        gui.row(
          gap: gap,
          padding: row_padding,
          align: :center,
          shrink: 0_f32,
          margin_left: inset_x,
          margin_right: inset_x,
          margin_top: 2_f32,
          margin_bottom: 2_f32
        ) do
          columns.each_with_index do |col, idx|
            ci = idx
            active = col.sortable && (ci == sort_col)
            arrow = active ? (sort_asc ? " ▴" : " ▾") : ""
            lbl = "#{col.title}#{arrow}"
            fg = active ? palette.cyan : palette.muted

            layout = L::Style.new(
              direction: :row,
              align: :center,
              width: col.width ? L::Length.points(col.width.not_nil!) : nil,
              height: L::Length.points(20_f32),
              grow: col.grow ? 1_f32 : 0_f32,
              shrink: col.grow ? 1_f32 : 0_f32
            )

            if col.sortable
              btn = Garnet::UI::Widgets.button(style: Garnet::UI::Style.new(layout: layout))
              btn << Garnet::UI::CursorHint.new(:hand)
              btn[Garnet::UI::Interactive].state.on(:click) { |ev| ev.defer { on_click.call(ci); nil } }
              btn << Garnet::UI::Widgets.label(
                Garnet::UI::Label.new(lbl, font, 10.5_f32, fg),
                Garnet::UI::Style.new(layout: L::Style.new(shrink: 0_f32))
              )
              gui.add(btn)
            else
              box = Garnet::UI::Widgets.panel(Garnet::UI::Style.new(layout: layout))
              box << Garnet::UI::Widgets.label(
                Garnet::UI::Label.new(lbl, font, 10.5_f32, fg),
                Garnet::UI::Style.new(layout: L::Style.new(shrink: 0_f32))
              )
              gui.add(box)
            end
          end
        end
      end
    end

    # Toggles sort column/direction cleanly, honoring `default_desc` when
    # switching to a new column.
    def self.next_sort(columns : Array(TableColumn), current_col : Int32, current_asc : Bool, clicked_col : Int32) : Tuple(Int32, Bool)
      if current_col == clicked_col
        {current_col, !current_asc}
      else
        desc = columns[clicked_col]?.try(&.default_desc) || false
        {clicked_col, !desc}
      end
    end

    # Creates a bounded-height hardware-clipped scroll view for table value rows.
    def self.rows_scroll_view(*, max_height : Float32? = nil, padding : Float32 = 0_f32, gap : Float32 = 0_f32) : Garnet::Entity
      layout = if mh = max_height
                 L::Style.new(
                   direction: :column,
                   gap: gap,
                   padding: padding,
                   width: L::Length.percent(100_f32),
                   max_height: L::Length.points(mh),
                   shrink: 0_f32
                 )
               else
                 L::Style.new(
                   direction: :column,
                   grow: 1_f32,
                   min_width: L::Length.points(0_f32),
                   min_height: L::Length.points(0_f32),
                   basis: L::Length.points(0_f32),
                   padding: padding,
                   gap: gap
                 )
               end
      sv = Garnet::UI::Widgets.scroll_view(layout)
      if st = sv[Garnet::UI::Style]?
        sv << Garnet::UI::Style.new(layout: st.layout, clip: true, rounded_clip: false)
      end
      sv
    end
  end
end
