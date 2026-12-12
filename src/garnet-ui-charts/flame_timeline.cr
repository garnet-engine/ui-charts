require "garnet-ui"
require "garnet-graphics"
require "./palette"
require "./hover_popover"

module Garnet::UI::Charts
  # One hit-testable span on a `FlameTimeline` track.
  record FlameSpan,
    id : UInt64,
    track_id : String,
    label : String,
    start_ms : Float64,
    duration_ms : Float64,
    depth : Int32,
    color : Garnet::Color,
    show_label : Bool = true,
    linkable : Bool = true,
    tip_title : String? = nil,
    tip_subtitle : String? = nil,
    tip_rows : Array(HoverRow) = [] of HoverRow,
    tip_lines : Array(String) = [] of String do
    def end_ms : Float64
      start_ms + duration_ms
    end
  end

  # One collapsible, selectable horizontal track on `FlameTimeline`.
  record FlameTrack,
    id : String,
    label : String,
    accent : Garnet::Color,
    spans : Array(FlameSpan),
    max_depth : Int32,
    total_ms : Float64 = 0.0

  # One directed causal flow edge linking two points across tracks.
  record FlameFlow,
    id : UInt64,
    from_track : String,
    from_ms : Float64,
    to_track : String,
    to_ms : Float64,
    label : String = ""

  # Hitbox caches for `FlameTimeline`.
  record FlameSpanHit, x : Float32, y : Float32, width : Float32, height : Float32, span : FlameSpan
  record FlameTrackToggleHit, x : Float32, y : Float32, width : Float32, height : Float32, track_id : String
  record FlameTrackHeaderHit, x : Float32, y : Float32, width : Float32, height : Float32, track_id : String

  # General-purpose microsecond-zoomable Chrome DevTools / Perfetto-style
  # collapsible multi-track flamegraph canvas with hover/selection-focused
  # directional causal flow arrows rendered on top and linked-span spotlighting.
  class FlameTimeline
    RULER_HEIGHT          = 22_f32
    HEADER_ROW_HEIGHT     = 24_f32
    COLLAPSED_LANE_HEIGHT = 26_f32
    SUB_ROW_HEIGHT        = 20_f32
    SUB_ROW_GAP           =  1_f32
    LANE_GAP              =  2_f32
    CHEVRON_WIDTH         = 24_f32
    MIN_ZOOM              =    1.0
    MAX_ZOOM              = 5000.0

    property tracks = [] of FlameTrack
    property flows = [] of FlameFlow
    property span_ms : Float64 = 0.0
    property empty_message : String = "No timeline spans recorded."
    property collapsed_tracks = Set(String).new
    property selected_track_id : String? = nil
    property hovered_track_id : String? = nil
    property selected_span : FlameSpan? = nil
    property hovered_span : FlameSpan? = nil
    property palette : Palette
    property sans : Garnet::Text::FontFamily
    property bold : Garnet::Text::FontFamily
    property mono : Garnet::Text::FontFamily

    property on_select_span : Proc(FlameSpan?, Nil)? = nil
    property on_select_track : Proc(String?, Nil)? = nil
    property on_toggle_track : Proc(String, Nil)? = nil
    property on_view_changed : Proc(Nil)? = nil
    property on_zoom_reset : Proc(Nil)? = nil

    getter zoom : Float64 = 1.0
    getter pan_ms : Float64 = 0.0

    @hits = [] of FlameSpanHit
    @toggle_hits = [] of FlameTrackToggleHit
    @header_hits = [] of FlameTrackHeaderHit
    @track_y_mid = {} of String => Float32
    @span_y_mid = {} of UInt64 => Float32
    @focused_roles = {} of UInt64 => Symbol
    @focused_flows = [] of Tuple(FlameFlow, Symbol, FlameSpan?)
    @dim_unlinked = false
    @pointer_down = false
    @dragging = false
    @down_span : FlameSpan? = nil
    @down_toggle : String? = nil
    @down_header : String? = nil
    @drag_start_x : Float32 = 0_f32
    @drag_start_pan : Float64 = 0.0
    @last_width : Float32 = 800_f32
    @last_local_x : Float32? = nil
    @interaction : Garnet::UI::Interaction? = nil
    @hover_x : Float32 = 0_f32
    @hover_y : Float32 = 0_f32

    def initialize(
      @sans : Garnet::Text::FontFamily,
      *,
      bold : Garnet::Text::FontFamily? = nil,
      mono : Garnet::Text::FontFamily? = nil,
      @palette : Palette = Palette.dark,
    )
      @bold = bold || @sans
      @mono = mono || @sans
    end

    def track_collapsed?(track_id : String) : Bool
      @collapsed_tracks.includes?(track_id)
    end

    def toggle_track(track_id : String) : Bool
      if @collapsed_tracks.includes?(track_id)
        @collapsed_tracks.delete(track_id)
        false
      else
        @collapsed_tracks << track_id
        true
      end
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

    def zoom_label : String
      PaintHelpers.format_duration_ms(visible_duration_ms)
    end

    def zoom_in(factor : Float64 = 2.0) : Nil
      set_zoom(@zoom * factor, preferred_anchor)
    end

    def zoom_out(factor : Float64 = 2.0) : Nil
      set_zoom(@zoom / factor, preferred_anchor)
    end

    def zoom_fit : Nil
      @zoom = 1.0
      @pan_ms = 0.0
      @on_view_changed.try &.call
      @on_zoom_reset.try &.call
    end

    def zoom_to_range(start_ms : Float64, end_ms : Float64) : Nil
      return if @span_ms <= 0.0
      dur = {end_ms - start_ms, 0.01}.max
      pad = dur * 0.15
      lo = (start_ms - pad).clamp(0.0, @span_ms)
      hi = (end_ms + pad).clamp(lo + 0.005, @span_ms)
      @zoom = (@span_ms / {hi - lo, 0.005}.max).clamp(MIN_ZOOM, MAX_ZOOM)
      max_pan = (@span_ms - visible_duration_ms).clamp(0.0, @span_ms)
      @pan_ms = lo.clamp(0.0, max_pan)
      @on_view_changed.try &.call
    end

    def set_zoom(value : Float64, anchor_fraction : Float64 = 0.5) : Nil
      clamped = value.clamp(MIN_ZOOM, MAX_ZOOM)
      old_vis = visible_duration_ms
      anchor_ms = @pan_ms + old_vis * anchor_fraction.clamp(0.0, 1.0)
      @zoom = clamped
      new_vis = visible_duration_ms
      max_pan = (@span_ms - new_vis).clamp(0.0, @span_ms)
      @pan_ms = (anchor_ms - new_vis * anchor_fraction.clamp(0.0, 1.0)).clamp(0.0, max_pan)
      @on_view_changed.try &.call
    end

    def pan_by(delta_ms : Float64) : Nil
      max_pan = (@span_ms - visible_duration_ms).clamp(0.0, @span_ms)
      @pan_ms = (@pan_ms + delta_ms).clamp(0.0, max_pan)
      @on_view_changed.try &.call
    end

    private def preferred_anchor : Float64
      if @interaction.try(&.hovered?) && (lx = @last_local_x)
        return (lx / @last_width.clamp(40_f32, 10_000_f32)).clamp(0_f32, 1_f32).to_f64
      end
      if sel = @selected_span
        mid = sel.start_ms + sel.duration_ms * 0.5
        vis = visible_duration_ms
        if vis > 0.0 && mid >= @pan_ms && mid <= @pan_ms + vis
          return ((mid - @pan_ms) / vis).clamp(0.0, 1.0)
        end
      end
      0.5
    end

    def track_height(track : FlameTrack) : Float32
      return COLLAPSED_LANE_HEIGHT if track_collapsed?(track.id)
      rows = {track.max_depth, 1}.max
      HEADER_ROW_HEIGHT + rows * SUB_ROW_HEIGHT + (rows - 1) * SUB_ROW_GAP + 6_f32
    end

    def total_height : Float32
      return RULER_HEIGHT + 80_f32 if @tracks.empty?
      RULER_HEIGHT + @tracks.sum { |t| track_height(t) + LANE_GAP } + 12_f32
    end

    def attach(entity : Garnet::Entity) : Nil
      entity << Garnet::UI::Bounds.new unless entity[Garnet::UI::Bounds]?
      entity << Garnet::UI::ContentPaint.new do |canvas, width, height|
        @last_width = width if width > 1_f32
        draw(canvas, width, height)
      end
      entity << Garnet::UI::WheelHandler.event do |wheel|
        next {0_f32, 0_f32} if @span_ms <= 0.0
        track_w = @last_width.clamp(40_f32, 10_000_f32)
        bounds_x = entity[Garnet::UI::Bounds]?.try(&.rect.try(&.x))
        local_x = bounds_x ? (wheel.x - bounds_x) : (@last_local_x || (@last_width * 0.5_f32))
        if wheel.delta_x.abs > wheel.delta_y.abs || wheel.modifiers.shift?
          delta = wheel.delta_x.abs > 0.01_f32 ? wheel.delta_x : wheel.delta_y
          pan_by((delta / track_w) * visible_duration_ms * 2.0)
          {wheel.delta_x, wheel.delta_y}
        elsif wheel.delta_y != 0_f32
          frac = (local_x / track_w).clamp(0_f32, 1_f32).to_f64
          factor = wheel.delta_y < 0 ? 1.35 : (1.0 / 1.35)
          set_zoom(@zoom * factor, frac)
          @on_zoom_reset.try &.call if factor < 1.0 && @zoom <= 1.001
          {0_f32, wheel.delta_y}
        else
          {0_f32, 0_f32}
        end
      end
      interactive = entity[Garnet::UI::Interactive]? || Garnet::UI::Interactive.new.tap { |comp| entity << comp }
      state = interactive.state
      @interaction = state
      state.on(:pointer_down) { |ev| handle_down(ev) }
      state.on(:pointer_move) { |ev| handle_move(ev) }
      state.on(:pointer_up) { |ev| handle_up(ev) }
      state.on(:pointer_cancel) do |_ev|
        @pointer_down = false
        @dragging = false
        @down_span = nil
        @down_toggle = nil
        @down_header = nil
      end
    end

    def hover_tip : HoverTip?
      return unless @interaction.try(&.hovered?)
      sp = @hovered_span || return
      rows = sp.tip_rows.dup
      lines = sp.tip_lines.dup
      in_cnt = 0
      out_cnt = 0
      @focused_flows.each do |(_fl, dir, _peer)|
        dir == :incoming ? (in_cnt += 1) : (out_cnt += 1)
      end
      if in_cnt > 0
        rows << HoverRow.new(@palette.cyan, "Incoming flows", in_cnt.to_s, line_swatch: true)
      end
      if out_cnt > 0
        rows << HoverRow.new(@palette.amber, "Outgoing flows", out_cnt.to_s, line_swatch: true)
      end
      HoverTip.new(
        key: "flame:#{sp.id}:#{in_cnt}:#{out_cnt}",
        title: sp.tip_title || sp.label,
        accent: sp.color,
        lines: lines,
        x: @hover_x,
        y: @hover_y,
        subtitle: sp.tip_subtitle || PaintHelpers.format_duration_ms(sp.duration_ms),
        rows: rows
      )
    end

    private def hit_test_span(x : Float32, y : Float32) : FlameSpan?
      @hits.reverse_each do |b|
        return b.span if x >= b.x && x <= b.x + b.width && y >= b.y && y <= b.y + b.height
      end
    end

    private def hit_test_toggle(x : Float32, y : Float32) : String?
      @toggle_hits.reverse_each do |b|
        return b.track_id if x >= b.x && x <= b.x + b.width && y >= b.y && y <= b.y + b.height
      end
    end

    private def hit_test_header(x : Float32, y : Float32) : String?
      @header_hits.reverse_each do |b|
        return b.track_id if x >= b.x && x <= b.x + b.width && y >= b.y && y <= b.y + b.height
      end
    end

    private def handle_down(event : Garnet::UI::Event) : Nil
      pos = event.local_position || return
      x, y = pos
      @pointer_down = true
      @dragging = false
      @down_toggle = hit_test_toggle(x, y)
      @down_header = @down_toggle ? nil : hit_test_header(x, y)
      @down_span = (@down_toggle || @down_header) ? nil : hit_test_span(x, y)
      @drag_start_x = x
      @drag_start_pan = @pan_ms
    end

    private def handle_move(event : Garnet::UI::Event) : Nil
      @hover_x = event.x
      @hover_y = event.y
      pos = event.local_position || return
      x, y = pos
      @last_local_x = x
      if @pointer_down && @zoom > 1.001 && @down_toggle.nil? && @down_header.nil?
        dx = x - @drag_start_x
        if @dragging || dx.abs > 4_f32
          @dragging = true
          delta_ms = -(dx / @last_width.clamp(40_f32, 10_000_f32)) * visible_duration_ms
          max_pan = (@span_ms - visible_duration_ms).clamp(0.0, @span_ms)
          @pan_ms = (@drag_start_pan + delta_ms).clamp(0.0, max_pan)
          @on_view_changed.try &.call
          return
        end
      end
      @hovered_track_id = hit_test_header(x, y) || hit_test_toggle(x, y)
      @hovered_span = hit_test_span(x, y)
    end

    private def handle_up(event : Garnet::UI::Event) : Nil
      toggled = @down_toggle
      header = @down_header
      span = @down_span
      was_drag = @dragging
      was_down = @pointer_down
      @pointer_down = false
      @dragging = false
      @down_span = nil
      @down_toggle = nil
      @down_header = nil
      return if !was_down || was_drag

      if tid = toggled
        event.defer do
          toggle_track(tid)
          @on_toggle_track.try &.call(tid)
        end
        return
      end

      if hid = header
        event.defer do
          next_sel = @selected_track_id == hid ? nil : hid
          @selected_track_id = next_sel
          @on_select_track.try &.call(next_sel)
        end
        return
      end

      event.defer do
        @selected_span = span
        @on_select_span.try &.call(span)
      end
    end

    private def dark? : Bool
      @palette.surface.red < 0.2_f32
    end

    def draw(canvas : Graphics::Recorder, width : Float32, height : Float32) : Nil
      unless @interaction.try(&.hovered?)
        @hovered_span = nil
        @hovered_track_id = nil
      end

      @hits.clear
      @toggle_hits.clear
      @header_hits.clear
      @track_y_mid.clear
      @span_y_mid.clear
      compute_focus_links

      bg = dark? ? Palette.rgb(0x0b0f17) : @palette.surface_inner
      PaintHelpers.fill_rect(canvas, 0.0, 0.0, width.to_f64, height.to_f64, bg)
      PaintHelpers.stroke_rect(canvas, 0.0, 0.0, width.to_f64, height.to_f64, @palette.border, 1.0)
      return if width <= 24_f32

      track_x = 1_f32
      track_w = width - 2_f32
      draw_ruler(canvas, track_x, track_w, height)

      if @tracks.empty?
        PaintHelpers.paint_text(canvas, @empty_message,
          16.0, (RULER_HEIGHT + 24_f32).to_f64, (width - 32_f32).to_f64, @sans, 12_f32, @palette.muted)
        return
      end

      cursor_y = RULER_HEIGHT + 2_f32
      @tracks.each_with_index do |track, idx|
        lh = track_height(track)
        @track_y_mid[track.id] = track_collapsed?(track.id) ? (cursor_y + lh * 0.5_f32) : (cursor_y + HEADER_ROW_HEIGHT + SUB_ROW_HEIGHT * 0.5_f32 + 2_f32)
        draw_track_body(canvas, track, idx, track_x, cursor_y, track_w, lh)
        draw_track_header(canvas, track, track_x, cursor_y, track_w, lh)
        cursor_y += lh + LANE_GAP
      end

      # Render directional causal flows for the hovered (or selected) span on top
      draw_focused_flows(canvas, track_x, track_w) unless @focused_flows.empty?
      draw_scrollbar(canvas, track_x, track_w, height) if @zoom > 1.001
    end

    private def compute_focus_links : Nil
      @focused_roles.clear
      @focused_flows.clear
      @dim_unlinked = false

      focus = @hovered_span || @selected_span
      return unless focus

      @focused_roles[focus.id] = :focus
      hovering = !@hovered_span.nil?
      @dim_unlinked = hovering

      return if !focus.linkable || @flows.empty?

      @flows.each do |fl|
        if fl.to_track == focus.track_id && fl.to_ms >= focus.start_ms - 0.15 && fl.to_ms <= focus.start_ms + 0.15
          peer = find_span_on_track(fl.from_track, fl.from_ms, match_end: false)
          @focused_flows << {fl, :incoming, peer}
          if p = peer
            @focused_roles[p.id] ||= :incoming_peer
          end
        elsif fl.from_track == focus.track_id && fl.from_ms >= focus.start_ms - 0.05 && fl.from_ms <= focus.end_ms + 0.05
          peer = find_span_on_track(fl.to_track, fl.to_ms, match_end: true, preferred_name: fl.label)
          @focused_flows << {fl, :outgoing, peer}
          if p = peer
            @focused_roles[p.id] ||= :outgoing_peer
          end
        end
      end

      @dim_unlinked = true if !hovering && !@focused_flows.empty?
    end

    private def find_span_on_track(track_id : String, at_ms : Float64, *, match_end : Bool, preferred_name : String? = nil) : FlameSpan?
      track = @tracks.find { |t| t.id == track_id } || return nil
      best : FlameSpan? = nil
      best_score = Float64::MAX
      track.spans.each do |sp|
        next unless sp.linkable
        if match_end
          dist = (sp.start_ms - at_ms).abs
          next if dist > 0.25 && !(at_ms >= sp.start_ms - 0.05 && at_ms <= sp.end_ms + 0.05)
          score = dist + (sp.depth * 0.05)
          score -= 0.1 if preferred_name && !preferred_name.empty? && sp.label == preferred_name
          if score < best_score
            best_score = score
            best = sp
          end
        else
          if at_ms >= sp.start_ms - 0.05 && at_ms <= sp.end_ms + 0.05
            score = sp.depth.to_f64 * 0.01
            if score < best_score
              best_score = score
              best = sp
            end
          else
            dist = {(sp.start_ms - at_ms).abs, (sp.end_ms - at_ms).abs}.min
            if dist <= 0.20 && dist + 1.0 < best_score
              best_score = dist + 1.0
              best = sp
            end
          end
        end
      end
      best
    end

    private def draw_ruler(canvas : Graphics::Recorder, track_x : Float32, track_w : Float32, height : Float32) : Nil
      ruler_bg = dark? ? Palette.rgb(0x131a27) : @palette.surface
      PaintHelpers.fill_rect(canvas, 1.0, 1.0, track_w.to_f64, (RULER_HEIGHT - 1_f32).to_f64, ruler_bg)
      PaintHelpers.fill_rect(canvas, 1.0, (RULER_HEIGHT - 1_f32).to_f64, track_w.to_f64, 1.0, @palette.border)
      return if @span_ms <= 0.0

      ticks = 10
      vis_start = @pan_ms
      vis_dur = visible_duration_ms
      ticks.times do |step|
        gx = track_x + (track_w * step / ticks.to_f32)
        PaintHelpers.fill_rect(canvas, gx.to_f64, (RULER_HEIGHT - 5_f32).to_f64, 1.0, (height - RULER_HEIGHT + 5_f32).to_f64, @palette.grid)
        t_ms = vis_start + vis_dur * step / ticks.to_f64
        PaintHelpers.paint_text(canvas, PaintHelpers.format_duration_ms(t_ms), (gx + 4_f32).to_f64, 4.0, (track_w / ticks - 8_f32).to_f64,
          @mono, 9.5_f32, @palette.muted)
      end
    end

    private def draw_track_body(canvas : Graphics::Recorder, track : FlameTrack, idx : Int32,
                                track_x : Float32, y : Float32, track_w : Float32, lh : Float32) : Nil
      collapsed = track_collapsed?(track.id)
      selected_track = @selected_track_id == track.id

      lane_bg = if dark?
                  idx.even? ? Palette.rgb(0x101622) : Palette.rgb(0x0d121c)
                else
                  idx.even? ? Palette.rgb(0xffffff) : Palette.rgb(0xf6f9fc)
                end
      PaintHelpers.fill_rect(canvas, track_x.to_f64, y.to_f64, track_w.to_f64, lh.to_f64, lane_bg)
      if selected_track
        PaintHelpers.fill_rect(canvas, track_x.to_f64, y.to_f64, track_w.to_f64, lh.to_f64, @palette.cyan.with_alpha(0.08_f32))
      end

      if collapsed
        draw_collapsed_spans(canvas, track, track_x, y, track_w, lh)
      else
        content_y = y + HEADER_ROW_HEIGHT
        vis_start = @pan_ms
        vis_dur = visible_duration_ms
        track.spans.each do |sp|
          draw_span_bar(canvas, sp, track_x, content_y, track_w, vis_start, vis_dur)
        end
      end
    end

    private def draw_track_header(canvas : Graphics::Recorder, track : FlameTrack,
                                  track_x : Float32, y : Float32, track_w : Float32, lh : Float32) : Nil
      collapsed = track_collapsed?(track.id)
      selected_track = @selected_track_id == track.id
      hovered_track = @hovered_track_id == track.id
      accent = selected_track ? @palette.cyan : track.accent
      dur_str = track.total_ms > 0.001 ? PaintHelpers.format_duration_ms(track.total_ms) : nil

      if collapsed
        pill_w = {210_f32, track_w * 0.42_f32}.min
        pill_bg = if selected_track
                    @palette.cyan.with_alpha(dark? ? 0.24_f32 : 0.18_f32)
                  elsif hovered_track
                    @palette.surface_inner.with_alpha(0.95_f32)
                  else
                    dark? ? Palette.rgba(0x0d121c, 0.92_f32) : Palette.rgba(0xffffff, 0.94_f32)
                  end
        PaintHelpers.fill_rect(canvas, track_x.to_f64, y.to_f64, pill_w.to_f64, lh.to_f64, pill_bg)
        PaintHelpers.fill_rect(canvas, (track_x + pill_w - 1_f32).to_f64, y.to_f64, 1.0, lh.to_f64, @palette.border)
        if selected_track
          PaintHelpers.fill_rect(canvas, track_x.to_f64, y.to_f64, track_w.to_f64, 1.5, @palette.cyan)
          PaintHelpers.fill_rect(canvas, track_x.to_f64, (y + lh - 1.5_f32).to_f64, track_w.to_f64, 1.5, @palette.cyan)
        end

        PaintHelpers.draw_chevron(canvas, track_x + 11_f32, y + lh * 0.5_f32, true, selected_track ? @palette.text : @palette.muted)
        PaintHelpers.fill_circle(canvas, (track_x + 24_f32).to_f64, (y + lh * 0.5_f32).to_f64, 3.2, accent)
        label_w = dur_str ? pill_w - 94_f32 : pill_w - 36_f32
        if txt = PaintHelpers.truncate_text(track.label, label_w, 10.5_f32)
          PaintHelpers.paint_text(canvas, txt, (track_x + 33_f32).to_f64, (y + 6_f32).to_f64, label_w.to_f64, @bold, 10.5_f32, @palette.text)
        end
        if d = dur_str
          PaintHelpers.paint_text_right(canvas, d, (track_x + pill_w - 8_f32).to_f64, (y + 6.5_f32).to_f64, @mono, 9.5_f32,
            selected_track ? @palette.text : @palette.muted)
        end
        @toggle_hits << FlameTrackToggleHit.new(track_x, y, CHEVRON_WIDTH, lh, track.id)
        @header_hits << FlameTrackHeaderHit.new(track_x + CHEVRON_WIDTH, y, pill_w - CHEVRON_WIDTH, lh, track.id)
      else
        hdr_h = HEADER_ROW_HEIGHT
        hdr_bg = if selected_track
                   @palette.cyan.with_alpha(dark? ? 0.24_f32 : 0.16_f32)
                 elsif hovered_track
                   @palette.surface_inner
                 else
                   dark? ? Palette.rgb(0x151d2b) : Palette.rgb(0xeff4fa)
                 end
        PaintHelpers.fill_rect(canvas, track_x.to_f64, y.to_f64, track_w.to_f64, hdr_h.to_f64, hdr_bg)
        PaintHelpers.fill_rect(canvas, track_x.to_f64, (y + hdr_h - 1_f32).to_f64, track_w.to_f64, 1.0, @palette.border)
        if selected_track
          PaintHelpers.fill_rect(canvas, track_x.to_f64, y.to_f64, track_w.to_f64, 1.5, @palette.cyan)
          PaintHelpers.fill_rect(canvas, track_x.to_f64, (y + lh - 1.5_f32).to_f64, track_w.to_f64, 1.5, @palette.cyan)
        end

        PaintHelpers.draw_chevron(canvas, track_x + 11_f32, y + hdr_h * 0.5_f32, false, selected_track ? @palette.text : @palette.muted)
        PaintHelpers.fill_circle(canvas, (track_x + 24_f32).to_f64, (y + hdr_h * 0.5_f32).to_f64, 3.2, accent)
        title = dur_str ? "#{track.label}   ·   #{dur_str}" : track.label
        PaintHelpers.paint_text(canvas, title, (track_x + 34_f32).to_f64, (y + 5_f32).to_f64, (track_w - 44_f32).to_f64,
          @bold, 10.5_f32, @palette.text)
        @toggle_hits << FlameTrackToggleHit.new(track_x, y, CHEVRON_WIDTH, hdr_h, track.id)
        @header_hits << FlameTrackHeaderHit.new(track_x + CHEVRON_WIDTH, y, track_w - CHEVRON_WIDTH, hdr_h, track.id)
      end
    end

    private def draw_collapsed_spans(canvas : Graphics::Recorder, track : FlameTrack,
                                     track_x : Float32, y : Float32, track_w : Float32, lh : Float32) : Nil
      vis_start = @pan_ms
      vis_dur = visible_duration_ms
      sy = y + 4_f32
      sh = lh - 8_f32
      mid_y = sy + sh * 0.5_f32
      track.spans.each do |sp|
        next if sp.end_ms < vis_start || sp.start_ms > vis_start + vis_dur
        rel_s = ((sp.start_ms - vis_start) / vis_dur).clamp(0.0, 1.0)
        rel_e = ((sp.end_ms - vis_start) / vis_dur).clamp(0.0, 1.0)
        sx = track_x + (rel_s * track_w).to_f32
        remain = track_x + track_w - sx
        next if remain <= 0.5_f32
        sw = ({((rel_e - rel_s) * track_w).to_f32, 2_f32}.max).clamp(0.5_f32, remain)
        role = @focused_roles[sp.id]?
        @span_y_mid[sp.id] = mid_y if role
        faded = @dim_unlinked && role.nil?
        col = faded ? sp.color.with_alpha(sp.color.alpha * 0.24_f32) : sp.color
        PaintHelpers.fill_rect(canvas, sx.to_f64, sy.to_f64, sw.to_f64, sh.to_f64, col)
        draw_span_highlight(canvas, sp, role, sx, sy, sw, sh)
        @hits << FlameSpanHit.new(sx, sy, sw, sh, sp)
      end
    end

    private def draw_span_bar(canvas : Graphics::Recorder, sp : FlameSpan,
                              track_x : Float32, content_y : Float32, track_w : Float32,
                              vis_start : Float64, vis_dur : Float64) : Nil
      return if sp.end_ms < vis_start || sp.start_ms > vis_start + vis_dur
      rel_s = ((sp.start_ms - vis_start) / vis_dur).clamp(0.0, 1.0)
      rel_e = ((sp.end_ms - vis_start) / vis_dur).clamp(0.0, 1.0)
      sx = track_x + (rel_s * track_w).to_f32
      remain = track_x + track_w - sx
      return if remain <= 0.5_f32
      raw_w = ((rel_e - rel_s) * track_w).to_f32
      sw = (raw_w > 4_f32 ? raw_w - 1_f32 : {raw_w, 2.5_f32}.max).clamp(0.5_f32, remain)
      sy = content_y + 3_f32 + sp.depth * (SUB_ROW_HEIGHT + SUB_ROW_GAP)
      sh = SUB_ROW_HEIGHT

      role = @focused_roles[sp.id]?
      @span_y_mid[sp.id] = sy + sh * 0.5_f32 if role
      faded = @dim_unlinked && role.nil?

      col = faded ? sp.color.with_alpha(sp.color.alpha * 0.24_f32) : sp.color
      PaintHelpers.fill_rect(canvas, sx.to_f64, sy.to_f64, sw.to_f64, sh.to_f64, col)
      edge_base = dark? ? Palette.rgba(0x080b12, 0.55_f32) : Palette.rgba(0x0f172a, 0.20_f32)
      edge_col = faded ? edge_base.with_alpha(edge_base.alpha * 0.30_f32) : edge_base
      PaintHelpers.stroke_rect(canvas, sx.to_f64, sy.to_f64, sw.to_f64, sh.to_f64, edge_col, 1.0)

      if sw >= 38_f32 && sp.show_label
        label = sw >= 120_f32 ? "#{sp.label}  #{PaintHelpers.format_duration_ms(sp.duration_ms)}" : sp.label
        if txt = PaintHelpers.truncate_text(label, sw - 8_f32, 9.5_f32)
          txt_col = faded ? @palette.muted.with_alpha(0.35_f32) : Palette.rgb(0x0b0f17)
          PaintHelpers.paint_text(canvas, txt, (sx + 4_f32).to_f64, (sy + 4_f32).to_f64, (sw - 8_f32).to_f64, @sans, 9.5_f32, txt_col)
        end
      end

      draw_span_highlight(canvas, sp, role, sx, sy, sw, sh)
      @hits << FlameSpanHit.new(sx, sy, sw, sh, sp)
    end

    private def draw_span_highlight(canvas : Graphics::Recorder, sp : FlameSpan, role : Symbol?,
                                    sx : Float32, sy : Float32, sw : Float32, sh : Float32) : Nil
      if @selected_span.try(&.id) == sp.id
        PaintHelpers.stroke_rect(canvas, sx.to_f64, sy.to_f64, sw.to_f64, sh.to_f64, @palette.amber, 2.0)
      elsif @hovered_span.try(&.id) == sp.id
        PaintHelpers.stroke_rect(canvas, sx.to_f64, sy.to_f64, sw.to_f64, sh.to_f64, @palette.text, 1.8)
      elsif role == :incoming_peer
        PaintHelpers.stroke_rect(canvas, sx.to_f64, sy.to_f64, sw.to_f64, sh.to_f64, @palette.cyan, 1.5)
      elsif role == :outgoing_peer
        PaintHelpers.stroke_rect(canvas, sx.to_f64, sy.to_f64, sw.to_f64, sh.to_f64, @palette.amber, 1.5)
      end
    end

    private def draw_focused_flows(canvas : Graphics::Recorder, track_x : Float32, track_w : Float32) : Nil
      focus = @hovered_span || @selected_span || return
      vis_start = @pan_ms
      vis_dur = visible_duration_ms
      vis_end = vis_start + vis_dur

      incoming = [] of Tuple(Float32, Float32, Float32, Float32)
      outgoing = [] of Tuple(Float32, Float32, Float32, Float32)

      @focused_flows.each do |(fl, dir, peer)|
        next if fl.to_ms < vis_start || fl.from_ms > vis_end
        y0 = if dir == :incoming
               (peer.try { |p| @span_y_mid[p.id]? }) || @track_y_mid[fl.from_track]?
             else
               @span_y_mid[focus.id]? || @track_y_mid[fl.from_track]?
             end
        y1 = if dir == :incoming
               @span_y_mid[focus.id]? || @track_y_mid[fl.to_track]?
             else
               (peer.try { |p| @span_y_mid[p.id]? }) || @track_y_mid[fl.to_track]?
             end
        next unless y0 && y1

        x0 = (track_x + (((fl.from_ms - vis_start) / vis_dur) * track_w).to_f32).clamp(track_x, track_x + track_w)
        x1 = (track_x + (((fl.to_ms - vis_start) / vis_dur) * track_w).to_f32).clamp(track_x, track_x + track_w)
        next if (x1 - x0).abs < 2_f32 && (y1 - y0).abs < 2_f32

        if dir == :incoming
          incoming << {x0, y0, x1, y1}
        else
          outgoing << {x0, y0, x1, y1}
        end
      end

      halo_col = dark? ? Palette.rgba(0x060910, 0.85_f32) : Palette.rgba(0xffffff, 0.90_f32)
      PaintHelpers.draw_directional_edges(canvas, incoming, @palette.cyan, halo_col) unless incoming.empty?
      PaintHelpers.draw_directional_edges(canvas, outgoing, @palette.amber, halo_col) unless outgoing.empty?
    end

    private def draw_scrollbar(canvas : Graphics::Recorder, track_x : Float32, track_w : Float32, height : Float32) : Nil
      bar_h = 6_f32
      bar_y = height - bar_h - 2_f32
      bar_bg = dark? ? Palette.rgb(0x131a27) : @palette.surface
      PaintHelpers.fill_rect(canvas, track_x.to_f64, bar_y.to_f64, track_w.to_f64, bar_h.to_f64, bar_bg)
      total = {@span_ms, 0.001}.max
      thumb_w = ((visible_duration_ms / total) * track_w).to_f32.clamp(20_f32, track_w)
      thumb_x = track_x + ((@pan_ms / total) * track_w).to_f32
      PaintHelpers.fill_rect(canvas, thumb_x.clamp(track_x, track_x + track_w - thumb_w).to_f64, (bar_y + 1_f32).to_f64,
        thumb_w.to_f64, (bar_h - 2_f32).to_f64, @palette.cyan.with_alpha(0.85_f32))
    end
  end
end
