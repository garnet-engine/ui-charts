module Garnet::UI::Charts
  # Color palette for chart surfaces, axes, text, and categorical series.
  struct Palette
    getter surface : Garnet::Color
    getter surface_inner : Garnet::Color
    getter border : Garnet::Color
    getter grid : Garnet::Color
    getter text : Garnet::Color
    getter muted : Garnet::Color
    getter crosshair : Garnet::Color
    getter tooltip_bg : Garnet::Color
    getter cyan : Garnet::Color
    getter emerald : Garnet::Color
    getter violet : Garnet::Color
    getter amber : Garnet::Color
    getter rose : Garnet::Color
    getter orange : Garnet::Color
    getter teal : Garnet::Color
    getter indigo : Garnet::Color

    def initialize(
      @surface = Palette.rgb(0x131a27),
      @surface_inner = Palette.rgb(0x1a2334),
      @border = Palette.rgb(0x222d40),
      @grid = Palette.rgba(0x2b3952, 0.45_f32),
      @text = Palette.rgb(0xeef2f9),
      @muted = Palette.rgb(0xa6b5cc),
      @crosshair = Palette.rgba(0x7dd3fc, 0.55_f32),
      @tooltip_bg = Palette.rgba(0x0b1019, 0.95_f32),
      @cyan = Palette.rgb(0x38bdf8),
      @emerald = Palette.rgb(0x34d399),
      @violet = Palette.rgb(0xa78bfa),
      @amber = Palette.rgb(0xfbbf24),
      @rose = Palette.rgb(0xfb7185),
      @orange = Palette.rgb(0xfb923c),
      @teal = Palette.rgb(0x2dd4bf),
      @indigo = Palette.rgb(0x818cf8),
    )
    end

    def self.dark : self
      new
    end

    def self.light : self
      new(
        surface: rgb(0xffffff),
        surface_inner: rgb(0xf4f7fb),
        border: rgb(0xdce3ee),
        grid: rgba(0xcbd5e1, 0.65_f32),
        text: rgb(0x0f172a),
        muted: rgb(0x475569),
        crosshair: rgba(0x0284c7, 0.55_f32),
        tooltip_bg: rgba(0xffffff, 0.96_f32),
        cyan: rgb(0x0284c7),
        emerald: rgb(0x059669),
        violet: rgb(0x7c3aed),
        amber: rgb(0xd97706),
        rose: rgb(0xe11d48),
        orange: rgb(0xea580c),
        teal: rgb(0x0d9488),
        indigo: rgb(0x4f46e5)
      )
    end

    # Decodes an sRGB hex color into Garnet's linear drawing color space
    # (matching `Garnet::UI::Theme.palette`), avoiding washed-out dark surfaces.
    def self.rgb(hex : Int) : Garnet::Color
      rgba(hex, 1_f32)
    end

    def self.rgba(hex : Int, alpha : Float32) : Garnet::Color
      decode = ->(shift : Int32) do
        v = ((hex >> shift) & 0xff) / 255_f32
        (v <= 0.04045_f32 ? v / 12.92_f32 : ((v + 0.055_f32) / 1.055_f32) ** 2.4_f32).to_f32
      end
      Garnet::Color.new(decode.call(16), decode.call(8), decode.call(0), alpha)
    end

    def series_colors : Array(Garnet::Color)
      [@cyan, @emerald, @violet, @amber, @teal, @orange, @indigo, @rose]
    end

    def color_for(label : String) : Garnet::Color
      h = 0_u32
      label.each_byte { |b| h = (h &* 31_u32) &+ b }
      colors = series_colors
      colors[(h % colors.size).to_i32]
    end
  end

  # Shared painting, drawing-cache, and numeric helpers used by chart widgets.
  module PaintHelpers
    # Small per-frame/retained Drawing cache: avoids rebuilding paths & re-shaping
    # text when a chart's data revision and viewport dimensions haven't changed.
    class DrawingCache
      @key : Tuple(UInt64, Float32, Float32)? = nil
      @drawing : Graphics::Drawing? = nil

      def draw(canvas : Graphics::Recorder, revision : UInt64, width : Float32, height : Float32, & : Graphics::Recorder -> Nil) : Nil
        key = {revision, width, height}
        if @key == key && (cached = @drawing)
          canvas.draw(cached)
          return
        end
        recorded = Graphics::Drawing.record do |rec|
          yield rec
        end
        @key = key
        @drawing = recorded
        canvas.draw(recorded)
      end

      def invalidate : Nil
        @key = nil
        @drawing = nil
      end
    end

    # Bounded shaped-text measurement & Drawing caches + shared GPU MSDF atlas cache so
    # chart labels render via fast MSDF textured quads with zero Core Text re-shaping on resize!
    @@width_cache = {} of Tuple(UInt64, String, Float32) => Float32
    @@drawing_cache = {} of Tuple(UInt64, String, Float32, Garnet::Color) => Tuple(Float32, Graphics::Drawing)
    @@card_cache = {} of Tuple(Int32, Int32, Int32, Garnet::Color, Garnet::Color) => Graphics::Drawing
    @@card_fill_cache = {} of Tuple(Int32, Int32, Int32, Garnet::Color) => Graphics::Drawing
    @@card_border_cache = {} of Tuple(Int32, Int32, Int32, Garnet::Color) => Graphics::Drawing
    @@card_mesh_cache = {} of Tuple(Int32, Int32, Int32) => Graphics::Mesh
    @@cache_lock = Thread::Mutex.new
    @@msdf_cache = UI::MsdfAtlasCache.new

    UNIT_CIRCLE = begin
      segs = 16
      positions = Array(Float32).new((segs + 1) * 2)
      uvs = Array(Float32).new((segs + 1) * 2, 0_f32)
      indices = Array(UInt32).new(segs * 3)
      positions << 0_f32 << 0_f32
      segs.times do |i|
        ang = (i.to_f64 / segs.to_f64) * ::Math::PI * 2.0
        positions << ::Math.cos(ang).to_f32 << ::Math.sin(ang).to_f32
      end
      segs.times do |i|
        next_i = (i + 1) % segs
        indices << 0_u32 << (i + 1).to_u32 << (next_i + 1).to_u32
      end
      Graphics::Mesh.new(
        Graphics::Stream(Float32).new(positions),
        Graphics::Stream(Float32).new(uvs),
        Graphics::Stream(UInt32).new(indices)
      )
    end

    CHEVRON_RIGHT = Graphics::Mesh.new(
      Graphics::Stream(Float32).new([-2.5_f32, -4_f32, 3.5_f32, 0_f32, -2.5_f32, 4_f32]),
      Graphics::Stream(Float32).new([0_f32, 0_f32, 0_f32, 0_f32, 0_f32, 0_f32]),
      Graphics::Stream(UInt32).new([0_u32, 1_u32, 2_u32])
    )

    CHEVRON_DOWN = Graphics::Mesh.new(
      Graphics::Stream(Float32).new([-4_f32, -2.5_f32, 4_f32, -2.5_f32, 0_f32, 3.5_f32]),
      Graphics::Stream(Float32).new([0_f32, 0_f32, 0_f32, 0_f32, 0_f32, 0_f32]),
      Graphics::Stream(UInt32).new([0_u32, 1_u32, 2_u32])
    )

    # Zero-allocation disclosure chevron (▸ / ▾) centered at (cx, cy).
    def self.draw_chevron(canvas : Graphics::Recorder, cx : Float32, cy : Float32, collapsed : Bool, color : Garnet::Color) : Nil
      canvas.save do
        canvas.translate(cx, cy)
        canvas.draw_mesh(
          collapsed ? CHEVRON_RIGHT : CHEVRON_DOWN,
          Graphics::Material.new(Graphics::TextureRegion.new(Graphics::Drawing.white), tint: color)
        )
      end
    end

    def self.truncate_text(text : String, max_width : Float32, size : Float32) : String?
      return if text.empty? || max_width <= 8_f32
      max_chars = (max_width / (size * 0.56_f32)).to_i
      return if max_chars < 2
      text.size > max_chars ? "#{text[0, max_chars - 1]}…" : text
    end

    def self.format_duration_ms(ms : Float64) : String
      if ms < 0.001
        "#{(ms * 1_000_000.0).round(0).to_i} ns"
      elsif ms < 1.0
        "#{(ms * 1000.0).round(1)} µs"
      elsif ms < 1000.0
        "#{ms.round(2)} ms"
      else
        "#{(ms / 1000.0).round(2)} s"
      end
    end

    def self.msdf_cache : UI::MsdfAtlasCache
      @@msdf_cache
    end

    def self.paint_card(canvas : Graphics::Recorder, width : Float32, height : Float32, palette : Palette, radius : Float32 = 10_f32) : Nil
      return unless width > 2 && height > 2
      key = {(width * 2_f32).round.to_i32, (height * 2_f32).round.to_i32, (radius * 2_f32).round.to_i32, palette.surface, palette.border}
      cached = @@cache_lock.synchronize { @@card_cache[key]? }
      unless cached
        cached = Graphics::Drawing.record do |rec|
          frame = P.round_rect(0.5, 0.5, width - 1.0, height - 1.0, radius.to_f64)
          rec.fill(frame, palette.surface)
          rec.stroke(frame, palette.border, Stroke.new(width: 1.0))
        end
        @@cache_lock.synchronize do
          @@card_cache.clear if @@card_cache.size >= 32
          @@card_cache[key] = cached
        end
      end
      canvas.draw(cached)
    end

    def self.paint_card_fill(canvas : Graphics::Recorder, width : Float32, height : Float32, palette : Palette, radius : Float32 = 10_f32) : Nil
      return unless width > 2 && height > 2
      key = {(width * 2_f32).round.to_i32, (height * 2_f32).round.to_i32, (radius * 2_f32).round.to_i32, palette.surface}
      cached = @@cache_lock.synchronize { @@card_fill_cache[key]? }
      unless cached
        cached = Graphics::Drawing.record do |rec|
          rec.fill(P.round_rect(0.5, 0.5, width - 1.0, height - 1.0, radius.to_f64), palette.surface)
        end
        @@cache_lock.synchronize do
          @@card_fill_cache.clear if @@card_fill_cache.size >= 32
          @@card_fill_cache[key] = cached
        end
      end
      canvas.draw(cached)
    end

    def self.paint_card_border(canvas : Graphics::Recorder, width : Float32, height : Float32, color : Garnet::Color, radius : Float32 = 10_f32) : Nil
      return unless width > 2 && height > 2
      key = {(width * 2_f32).round.to_i32, (height * 2_f32).round.to_i32, (radius * 2_f32).round.to_i32, color}
      cached = @@cache_lock.synchronize { @@card_border_cache[key]? }
      unless cached
        cached = Graphics::Drawing.record do |rec|
          rec.stroke(P.round_rect(0.5, 0.5, width - 1.0, height - 1.0, radius.to_f64), color, Stroke.new(width: 1.0))
        end
        @@cache_lock.synchronize do
          @@card_border_cache.clear if @@card_border_cache.size >= 128
          @@card_border_cache[key] = cached
        end
      end
      canvas.draw(cached)
    end

    # Fills the rounded card interior with a `Graphics::Gradient` in card-local pixel coordinates
    # (`0..width`, `0..height`), using a cached rounded-rect mesh so corners match the card border
    # cleanly with zero corner bleed and zero per-frame tessellation.
    def self.card_mesh(width : Float32, height : Float32, radius : Float32 = 10_f32) : Graphics::Mesh?
      return unless width > 2 && height > 2
      key = {(width * 2_f32).round.to_i32, (height * 2_f32).round.to_i32, (radius * 2_f32).round.to_i32}
      mesh = @@cache_lock.synchronize { @@card_mesh_cache[key]? }
      unless mesh
        built = P.round_rect(0.5, 0.5, width - 1.0, height - 1.0, radius.to_f64).tessellation(Vector::FillRule::NonZero, 0.1)
        return unless built
        pos = built.positions
        inv_w = 1_f32 / width
        inv_h = 1_f32 / height
        uvs = Array(Float32).new(pos.size)
        i = 0
        while i < pos.size
          uvs << (pos[i] * inv_w).clamp(0_f32, 1_f32)
          uvs << (pos[i + 1] * inv_h).clamp(0_f32, 1_f32)
          i += 2
        end
        mesh = Graphics::Mesh.new(pos, Graphics::Stream(Float32).new(uvs), built.indices)
        @@cache_lock.synchronize do
          @@card_mesh_cache.clear if @@card_mesh_cache.size >= 128
          @@card_mesh_cache[key] = mesh
        end
      end
      mesh
    end

    def self.fill_card_gradient(canvas : Graphics::Recorder, width : Float32, height : Float32, gradient : Graphics::Gradient, radius : Float32 = 10_f32) : Nil
      mesh = card_mesh(width, height, radius) || return
      canvas.draw_mesh(mesh, Graphics::Material.new(Graphics::TextureRegion.new(Graphics::Drawing.white), gradient: gradient))
    end

    def self.fill_rounded_rect(canvas : Graphics::Recorder, x : Float64, y : Float64, w : Float64, h : Float64, color : Garnet::Color, radius : Float32 = 6_f32) : Nil
      wf = w.to_f32
      hf = h.to_f32
      return unless wf > 2_f32 && hf > 2_f32
      r = {radius, {wf, hf}.min * 0.48_f32}.min
      mesh = card_mesh(wf, hf, r)
      canvas.save do
        canvas.translate(x.to_f32, y.to_f32)
        if m = mesh
          canvas.draw_mesh(m, Graphics::Material.new(Graphics::TextureRegion.new(Graphics::Drawing.white), tint: color))
        else
          fill_rect(canvas, 0.0, 0.0, w, h, color)
        end
      end
    end

    def self.fill_rounded_rect_gradient(canvas : Graphics::Recorder, x : Float64, y : Float64, w : Float64, h : Float64, gradient : Graphics::Gradient, radius : Float32 = 6_f32) : Nil
      wf = w.to_f32
      hf = h.to_f32
      return unless wf > 2_f32 && hf > 2_f32
      r = {radius, {wf, hf}.min * 0.48_f32}.min
      mesh = card_mesh(wf, hf, r)
      canvas.save do
        canvas.translate(x.to_f32, y.to_f32)
        if m = mesh
          canvas.draw_mesh(m, Graphics::Material.new(Graphics::TextureRegion.new(Graphics::Drawing.white), gradient: gradient))
        else
          fill_rect_gradient(canvas, 0.0, 0.0, w, h, gradient)
        end
      end
    end

    def self.stroke_rounded_rect(canvas : Graphics::Recorder, x : Float64, y : Float64, w : Float64, h : Float64, color : Garnet::Color, radius : Float32 = 6_f32) : Nil
      wf = w.to_f32
      hf = h.to_f32
      return unless wf > 2_f32 && hf > 2_f32
      r = {radius, {wf, hf}.min * 0.48_f32}.min
      canvas.save do
        canvas.translate(x.to_f32, y.to_f32)
        paint_card_border(canvas, wf, hf, color, radius: r)
      end
    end

    def self.format_compact_count(v : Float64) : String
      return "0" unless v.finite? && v > 0.0
      if v >= 1_000_000_000.0
        "#{(v / 1_000_000_000.0).round(1)}B"
      elsif v >= 1_000_000.0
        "#{(v / 1_000_000.0).round(1)}M"
      elsif v >= 1_000.0
        "#{(v / 1_000.0).round(1)}K"
      else
        v.round(0).to_i64.to_s
      end
    end

    TOOLTIP_GLASS_BLUR = Graphics::BackdropBlur.new(7.0_f32)

    # Paints a rounded frosted-glass tooltip card directly on a chart canvas
    # matching `HoverPopover.glass_box` (backdrop blur + translucent tint + crisp border).
    def self.paint_glass_tooltip_box(
      canvas : Graphics::Recorder,
      x : Float64,
      y : Float64,
      w : Float64,
      h : Float64,
      palette : Palette,
      *,
      radius : Float32 = 8_f32,
    ) : Nil
      wf = w.to_f32
      hf = h.to_f32
      return unless wf > 2_f32 && hf > 2_f32
      dark = palette.surface.red < 0.2_f32
      fill = palette.tooltip_bg.with_alpha(dark ? 0.78_f32 : 0.84_f32)
      mesh = card_mesh(wf, hf, radius)
      canvas.save do
        canvas.translate(x.to_f32, y.to_f32)
        canvas.backdrop_blur(TOOLTIP_GLASS_BLUR, wf, hf, mesh: mesh)
        if m = mesh
          canvas.draw_mesh(m, Graphics::Material.new(Graphics::TextureRegion.new(Graphics::Drawing.white), tint: fill))
        else
          fill_rect(canvas, 0.0, 0.0, w, h, fill)
        end
        paint_card_border(canvas, wf, hf, palette.border, radius: radius)
      end
    end

    # Fast GPU quad rectangle filled with a `Graphics::Gradient` in normalized `0..1` quad space.
    def self.fill_rect_gradient(canvas : Graphics::Recorder, x : Float64, y : Float64, w : Float64, h : Float64, gradient : Graphics::Gradient) : Nil
      wf = w.to_f32
      hf = h.to_f32
      return unless wf > 0_f32 && hf > 0_f32
      canvas.save do
        canvas.translate(x.to_f32, y.to_f32)
        canvas.scale(wf, hf)
        canvas.draw_mesh(Graphics::Drawing::QUAD,
          Graphics::Material.new(Graphics::TextureRegion.new(Graphics::Drawing.white), gradient: gradient))
      end
    end

    # Fast GPU quad rectangle (zero vector tessellation, zero new GPU buffers, batched by DrawBatcher2D).
    def self.fill_rect(canvas : Graphics::Recorder, x : Float64, y : Float64, w : Float64, h : Float64, color : Garnet::Color) : Nil
      wf = w.to_f32
      hf = h.to_f32
      return unless wf > 0_f32 && hf > 0_f32
      canvas.save do
        canvas.translate(x.to_f32, y.to_f32)
        canvas.scale(wf, hf)
        canvas.draw_mesh(Graphics::Drawing::QUAD,
          Graphics::Material.new(Graphics::TextureRegion.new(Graphics::Drawing.white), tint: color))
      end
    end

    # Fast 4-quad rectangular outline (zero vector tessellation, zero new GPU buffers).
    def self.stroke_rect(canvas : Graphics::Recorder, x : Float64, y : Float64, w : Float64, h : Float64, color : Garnet::Color, width : Float64 = 1.0) : Nil
      return unless w > 0.0 && h > 0.0 && width > 0.0
      t = {width, {w, h}.min * 0.5}.min
      fill_rect(canvas, x, y, w, t, color)
      fill_rect(canvas, x, y + h - t, w, t, color)
      inner_h = h - t * 2.0
      if inner_h > 0.0
        fill_rect(canvas, x, y + t, t, inner_h, color)
        fill_rect(canvas, x + w - t, y + t, t, inner_h, color)
      end
    end

    # Fast instanced-like circle using a single shared unit-circle mesh (zero vector tessellation).
    def self.fill_circle(canvas : Graphics::Recorder, cx : Float64, cy : Float64, r : Float64, color : Garnet::Color) : Nil
      rf = r.to_f32
      return unless rf > 0_f32
      canvas.save do
        canvas.translate(cx.to_f32, cy.to_f32)
        canvas.scale(rf, rf)
        canvas.draw_mesh(UNIT_CIRCLE,
          Graphics::Material.new(Graphics::TextureRegion.new(Graphics::Drawing.white), tint: color))
      end
    end

    def self.paint_text(
      canvas : Graphics::Recorder,
      text : String,
      x : Float64,
      y : Float64,
      max_width : Float64,
      family : Text::FontFamily,
      size : Float32,
      color : Garnet::Color,
    ) : Float32
      return 0_f32 if text.empty? || max_width <= 2.0
      key = {family.object_id, text, size, color}
      cached = @@cache_lock.synchronize { @@drawing_cache[key]? }
      w, drawing = if cached
                     cached
                   else
                     lbl = UI::Label.new(text, family, size, color)
                     measured_w = lbl.measure(L::Constraints.new(2000_f32, size * 2_f32, false, false)).width
                     drw = lbl.drawing(2000_f32, color, msdf_atlas: @@msdf_cache)
                     pair = {measured_w, drw}
                     @@cache_lock.synchronize do
                       @@drawing_cache.clear if @@drawing_cache.size >= 256
                       @@drawing_cache[key] = pair
                       @@width_cache.clear if @@width_cache.size >= 512
                       @@width_cache[{family.object_id, text, size}] = measured_w
                     end
                     pair
                   end
      canvas.save do
        canvas.translate(x.to_f32, y.to_f32)
        canvas.draw(drawing)
      end
      w
    end

    def self.measure_width(text : String, family : Text::FontFamily, size : Float32) : Float32
      return 0_f32 if text.empty?
      key = {family.object_id, text, size}
      @@cache_lock.synchronize do
        if cached = @@width_cache[key]?
          return cached
        end
      end
      w = UI::Label.new(text, family, size).measure(L::Constraints.new(2000_f32, size * 2_f32, false, false)).width
      @@cache_lock.synchronize do
        @@width_cache.clear if @@width_cache.size > 1024
        @@width_cache[key] = w
      end
      w
    end

    def self.paint_text_right(
      canvas : Graphics::Recorder,
      text : String,
      right_x : Float64,
      y : Float64,
      family : Text::FontFamily,
      size : Float32,
      color : Garnet::Color,
    ) : Float32
      w = measure_width(text, family, size)
      paint_text(canvas, text, right_x - w, y, (w + 8_f32).to_f64, family, size, color)
      w
    end

    def self.paint_text_centered(
      canvas : Graphics::Recorder,
      text : String,
      center_x : Float64,
      y : Float64,
      family : Text::FontFamily,
      size : Float32,
      color : Garnet::Color,
    ) : Float32
      w = measure_width(text, family, size)
      paint_text(canvas, text, center_x - w * 0.5, y, (w + 8_f32).to_f64, family, size, color)
      w
    end

    def self.text_shadow_color(palette : Palette) : Garnet::Color
      palette.surface.red < 0.2_f32 ? Palette.rgba(0x04070d, 0.88_f32) : Palette.rgba(0xffffff, 0.92_f32)
    end

    def self.paint_text_shadowed(
      canvas : Graphics::Recorder,
      text : String,
      x : Float64,
      y : Float64,
      max_width : Float64,
      family : Text::FontFamily,
      size : Float32,
      color : Garnet::Color,
      shadow : Garnet::Color,
    ) : Float32
      paint_text(canvas, text, x + 0.5, y + 1.0, max_width, family, size, shadow)
      paint_text(canvas, text, x, y, max_width, family, size, color)
    end

    def self.paint_text_right_shadowed(
      canvas : Graphics::Recorder,
      text : String,
      right_x : Float64,
      y : Float64,
      family : Text::FontFamily,
      size : Float32,
      color : Garnet::Color,
      shadow : Garnet::Color,
    ) : Float32
      w = measure_width(text, family, size)
      paint_text_shadowed(canvas, text, right_x - w, y, (w + 8_f32).to_f64, family, size, color, shadow)
      w
    end

    def self.paint_text_centered_shadowed(
      canvas : Graphics::Recorder,
      text : String,
      center_x : Float64,
      y : Float64,
      family : Text::FontFamily,
      size : Float32,
      color : Garnet::Color,
      shadow : Garnet::Color,
    ) : Float32
      w = measure_width(text, family, size)
      paint_text_shadowed(canvas, text, center_x - w * 0.5, y, (w + 8_f32).to_f64, family, size, color, shadow)
      w
    end

    def self.measure_wrapped(text : String, max_width : Float32, family : Text::FontFamily, size : Float32) : Tuple(Float32, Float32)
      return {0_f32, 0_f32} if text.empty? || max_width <= 2_f32
      lbl = UI::Label.new(text, family, size, Garnet::Color::WHITE)
      sz = lbl.measure(L::Constraints.new(max_width, 2000_f32, false, false))
      {sz.width, sz.height}
    end

    def self.paint_wrapped_text(
      canvas : Graphics::Recorder,
      text : String,
      x : Float64,
      y : Float64,
      max_width : Float32,
      family : Text::FontFamily,
      size : Float32,
      color : Garnet::Color,
    ) : Nil
      return if text.empty? || max_width <= 2_f32
      lbl = UI::Label.new(text, family, size, color)
      drw = lbl.drawing(max_width, color, msdf_atlas: @@msdf_cache)
      canvas.save do
        canvas.translate(x.to_f32, y.to_f32)
        canvas.draw(drw)
      end
    end

    def self.paint_wrapped_text_shadowed(
      canvas : Graphics::Recorder,
      text : String,
      x : Float64,
      y : Float64,
      max_width : Float32,
      family : Text::FontFamily,
      size : Float32,
      color : Garnet::Color,
      shadow : Garnet::Color,
    ) : Nil
      paint_wrapped_text(canvas, text, x + 0.5, y + 1.0, max_width, family, size, shadow)
      paint_wrapped_text(canvas, text, x, y, max_width, family, size, color)
    end

    def self.nice_ceiling(value : Float64) : Float64
      return 1.0 if value <= 0.0 || !value.finite?
      exp = 10.0 ** ::Math.log10(value).floor
      frac = value / exp
      nice = if frac <= 1.0
               1.0
             elsif frac <= 2.0
               2.0
             elsif frac <= 5.0
               5.0
             else
               10.0
             end
      nice * exp
    end

    def self.format_number(v : Float64) : String
      return "0" unless v.finite?
      if v.abs >= 100.0
        v.round(0).to_i64.to_s
      elsif v.abs >= 10.0
        v.round(1).to_s
      else
        v.round(2).to_s
      end
    end

    # Single-quad GPU-friendly horizontal gridline (zero vector tessellation).
    def self.grid_h_line(canvas : Graphics::Recorder, x1 : Float64, x2 : Float64, y : Float64, color : Garnet::Color) : Nil
      w = (x2 - x1).to_f32
      return unless w > 0_f32
      canvas.save do
        canvas.translate(x1.to_f32, (y - 0.5).to_f32)
        canvas.scale(w, 1_f32)
        canvas.draw_mesh(Graphics::Drawing::QUAD,
          Graphics::Material.new(Graphics::TextureRegion.new(Graphics::Drawing.white), tint: color))
      end
    end

    # Direct O(N) triangle-strip area fill under a monotone polyline `(xs[i], ys[i])` down to `base_y`.
    # Supports either a solid `color` or a `Graphics::Gradient` in canvas coordinates.
    # Avoids O(N^2) vector scanbeam triangulation on live-updating charts.
    def self.fill_area_strip(canvas : Graphics::Recorder, xs : Array(Float32), ys : Array(Float32), base_y : Float32, color : Garnet::Color, gradient : Graphics::Gradient? = nil) : Nil
      n = xs.size
      return if n < 2 || ys.size < n
      positions = Array(Float32).new(n * 4)
      indices = Array(UInt32).new((n - 1) * 6)
      n.times do |i|
        x = xs.unsafe_fetch(i)
        y = ys.unsafe_fetch(i)
        positions << x << y << x << base_y
      end
      (n - 1).times do |i|
        b = (i * 2).to_u32
        indices << b << (b + 1) << (b + 2)
        indices << (b + 2) << (b + 1) << (b + 3)
      end
      mesh = Graphics::Mesh.new(
        Graphics::Stream(Float32).new(positions),
        Graphics::Stream(Float32).new(Array(Float32).new(positions.size, 0_f32)),
        Graphics::Stream(UInt32).new(indices)
      )
      material = if grad = gradient
                   Graphics::Material.new(Graphics::TextureRegion.new(Graphics::Drawing.white), gradient: grad)
                 else
                   Graphics::Material.new(Graphics::TextureRegion.new(Graphics::Drawing.white), tint: color)
                 end
      canvas.draw(Graphics::MeshPrimitive.new(Graphics::Draw.new(mesh, material, transient: true)))
    end

    # Direct O(N) ribbon-quad polyline stroke with beveled joins.
    # Avoids O(N^2) stroke_outline + scanbeam triangulation on live-updating charts.
    def self.stroke_polyline(canvas : Graphics::Recorder, xs : Array(Float32), ys : Array(Float32), width : Float32, color : Garnet::Color) : Nil
      n = xs.size
      return if n < 2 || ys.size < n || width <= 0_f32
      half = width * 0.5_f32
      segs = n - 1
      positions = Array(Float32).new(segs * 8)
      indices = Array(UInt32).new(segs * 6 + (segs - 1) * 6)
      prev_vbase = -1
      segs.times do |i|
        x0 = xs.unsafe_fetch(i)
        y0 = ys.unsafe_fetch(i)
        x1 = xs.unsafe_fetch(i + 1)
        y1 = ys.unsafe_fetch(i + 1)
        dx = x1 - x0
        dy = y1 - y0
        len = ::Math.sqrt((dx * dx + dy * dy).to_f64).to_f32
        next if len < 1e-4_f32
        nx = -dy / len * half
        ny = dx / len * half
        vbase = (positions.size // 2).to_u32
        positions << (x0 + nx) << (y0 + ny)
        positions << (x0 - nx) << (y0 - ny)
        positions << (x1 + nx) << (y1 + ny)
        positions << (x1 - nx) << (y1 - ny)
        indices << vbase << (vbase + 1) << (vbase + 2)
        indices << (vbase + 2) << (vbase + 1) << (vbase + 3)
        if prev_vbase >= 0
          pb = prev_vbase.to_u32
          # Bridge consecutive segment endpoints with two triangles to close outer corners cleanly.
          indices << (pb + 2) << (pb + 3) << vbase
          indices << (pb + 3) << vbase << (vbase + 1)
        end
        prev_vbase = vbase.to_i32
      end
      return if indices.empty?
      mesh = Graphics::Mesh.new(
        Graphics::Stream(Float32).new(positions),
        Graphics::Stream(Float32).new(Array(Float32).new(positions.size, 0_f32)),
        Graphics::Stream(UInt32).new(indices)
      )
      material = Graphics::Material.new(Graphics::TextureRegion.new(Graphics::Drawing.white), tint: color)
      canvas.draw(Graphics::MeshPrimitive.new(Graphics::Draw.new(mesh, material, transient: true)))
    end

    # Downsamples `values` to at most `max_points` by partitioning the interior
    # into contiguous non-overlapping buckets covering every single index and
    # taking each bucket's peak (maximum) value while preserving first and last.
    # Guarantees isolated spikes never alias out and flicker as a sliding window advances.
    def self.downsample(values : Array(Float64), max_points : Int32) : Array(Float64)
      n = values.size
      return values if n <= max_points || max_points < 2
      return [values.first, values.last] if max_points == 2

      out = Array(Float64).new(max_points)
      out << values.first

      interior_buckets = max_points - 2
      interior_count = n - 2
      interior_buckets.times do |b|
        lo = 1 + ((b * interior_count) // interior_buckets)
        hi = 1 + ((((b + 1) * interior_count) // interior_buckets) - 1)
        hi = lo if hi < lo
        peak = values.unsafe_fetch(lo)
        (lo + 1).upto(hi) do |idx|
          v = values.unsafe_fetch(idx)
          peak = v if v > peak
        end
        out << peak
      end

      out << values.last
      out
    end

    # Downsamples `values` alongside matching `timestamps` (`Int64`), keeping
    # the exact timestamp of each bucket's winning peak sample so isolated spikes
    # slide smoothly across a time-scaled sparkline without flickering.
    def self.downsample_with_timestamps(values : Array(Float64), timestamps : Array(Int64), max_points : Int32) : Tuple(Array(Float64), Array(Int64))
      n = values.size
      return {values, timestamps} if n <= max_points || max_points < 2 || timestamps.size != n
      return {[values.first, values.last], [timestamps.first, timestamps.last]} if max_points == 2

      out_v = Array(Float64).new(max_points)
      out_t = Array(Int64).new(max_points)
      out_v << values.first
      out_t << timestamps.first

      interior_buckets = max_points - 2
      interior_count = n - 2
      interior_buckets.times do |b|
        lo = 1 + ((b * interior_count) // interior_buckets)
        hi = 1 + ((((b + 1) * interior_count) // interior_buckets) - 1)
        hi = lo if hi < lo
        best_idx = lo
        peak = values.unsafe_fetch(lo)
        (lo + 1).upto(hi) do |idx|
          v = values.unsafe_fetch(idx)
          if v > peak
            peak = v
            best_idx = idx
          end
        end
        out_v << peak
        out_t << timestamps.unsafe_fetch(best_idx)
      end

      out_v << values.last
      out_t << timestamps.last
      {out_v, out_t}
    end

    # Downsamples an Int64 timestamp array using the exact same bucket boundaries
    # as `downsample` (taking each bucket's midpoint timestamp).
    def self.downsample_i64(values : Array(Int64), max_points : Int32) : Array(Int64)
      n = values.size
      return values if n <= max_points || max_points < 2
      return [values.first, values.last] if max_points == 2

      out = Array(Int64).new(max_points)
      out << values.first

      interior_buckets = max_points - 2
      interior_count = n - 2
      interior_buckets.times do |b|
        lo = 1 + ((b * interior_count) // interior_buckets)
        hi = 1 + ((((b + 1) * interior_count) // interior_buckets) - 1)
        hi = lo if hi < lo
        out << values.unsafe_fetch((lo + hi) // 2)
      end

      out << values.last
      out
    end

    # Renders smooth directional cubic Bezier edges `(x0, y0, x1, y1)` with a
    # contrast halo, filled source origin dots, tangent-aligned destination
    # arrowheads, and midpoint directional chevrons on longer curves, packed
    # into transient meshes (zero GPU buffer leaks).
    def self.draw_directional_edges(
      canvas : Graphics::Recorder,
      edges : Array(Tuple(Float32, Float32, Float32, Float32)),
      color : Garnet::Color,
      halo_color : Garnet::Color,
      *,
      thickness : Float32 = 2.0_f32,
    ) : Nil
      return if edges.empty?
      draw_bezier_arrow_batch(canvas, edges, halo_color, thickness + 2.4_f32, arrow_scale: 1.25_f32)
      draw_bezier_arrow_batch(canvas, edges, color, thickness, arrow_scale: 1.0_f32)
      edges.each do |(x0, y0, _x1, _y1)|
        fill_circle(canvas, x0.to_f64, y0.to_f64, (thickness * 2.3_f32).to_f64, halo_color)
        fill_circle(canvas, x0.to_f64, y0.to_f64, (thickness * 1.5_f32).to_f64, color)
      end
    end

    private def self.draw_bezier_arrow_batch(
      canvas : Graphics::Recorder,
      arrows : Array(Tuple(Float32, Float32, Float32, Float32)),
      color : Garnet::Color,
      thickness : Float32,
      *,
      arrow_scale : Float32 = 1.0_f32,
    ) : Nil
      return if arrows.empty?
      segs = 12
      positions = Array(Float32).new(arrows.size * (segs * 8 + 12))
      indices = Array(UInt32).new(arrows.size * (segs * 6 + 6))
      half = thickness * 0.5_f32

      arrows.each do |(x0, y0, x1, y1)|
        span_x = (x1 - x0).abs
        span_y = (y1 - y0).abs
        dx = {span_x * 0.42_f32, {span_y * 0.22_f32, 24_f32}.min}.max
        cx0 = x0 + dx
        cx1 = x1 - dx

        px = x0
        py = y0
        mid_x = x0
        mid_y = y0
        mid_vx = 1_f32
        mid_vy = 0_f32
        end_vx = 1_f32
        end_vy = 0_f32

        1.upto(segs) do |i|
          t = i.to_f32 / segs.to_f32
          u = 1_f32 - t
          qx = u*u*u*x0 + 3_f32*u*u*t*cx0 + 3_f32*u*t*t*cx1 + t*t*t*x1
          qy = u*u*u*y0 + 3_f32*u*u*t*y0 + 3_f32*u*t*t*y1 + t*t*t*y1

          vx = qx - px
          vy = qy - py
          len = ::Math.sqrt(vx * vx + vy * vy).to_f32
          if len > 0.05_f32
            nx = -vy / len * half
            ny = vx / len * half
            base = (positions.size // 2).to_u32
            positions << (px + nx) << (py + ny)
            positions << (px - nx) << (py - ny)
            positions << (qx - nx) << (qy - ny)
            positions << (qx + nx) << (qy + ny)
            indices << base << (base + 1) << (base + 2) << base << (base + 2) << (base + 3)

            if i == segs // 2
              mid_x = qx
              mid_y = qy
              mid_vx = vx / len
              mid_vy = vy / len
            end
            if i == segs
              end_vx = vx / len
              end_vy = vy / len
            end
          end
          px = qx
          py = qy
        end

        ah = 9.5_f32 * arrow_scale
        aw = 4.6_f32 * arrow_scale
        pnx = -end_vy
        pny = end_vx
        bx = x1 - end_vx * ah
        by = y1 - end_vy * ah
        base = (positions.size // 2).to_u32
        positions << x1 << y1
        positions << (bx + pnx * aw) << (by + pny * aw)
        positions << (bx - pnx * aw) << (by - pny * aw)
        indices << base << (base + 1) << (base + 2)

        if ::Math.sqrt(span_x * span_x + span_y * span_y) >= 48_f32
          mah = 7.0_f32 * arrow_scale
          maw = 3.6_f32 * arrow_scale
          mpnx = -mid_vy
          mpny = mid_vx
          tip_x = mid_x + mid_vx * (mah * 0.5_f32)
          tip_y = mid_y + mid_vy * (mah * 0.5_f32)
          mbx = tip_x - mid_vx * mah
          mby = tip_y - mid_vy * mah
          mbase = (positions.size // 2).to_u32
          positions << tip_x << tip_y
          positions << (mbx + mpnx * maw) << (mby + mpny * maw)
          positions << (mbx - mpnx * maw) << (mby - mpny * maw)
          indices << mbase << (mbase + 1) << (mbase + 2)
        end
      end

      return if indices.empty?
      mesh = Graphics::Mesh.new(
        Graphics::Stream(Float32).new(positions),
        Graphics::Stream(Float32).new(Array(Float32).new(positions.size, 0_f32)),
        Graphics::Stream(UInt32).new(indices)
      )
      mat = Graphics::Material.new(Graphics::TextureRegion.new(Graphics::Drawing.white), tint: color)
      canvas.draw(Graphics::MeshPrimitive.new(Graphics::Draw.new(mesh, mat, transient: true)))
    end

    # Formats a positive duration in milliseconds for compact X-axis labels (e.g. "30s", "1m", "2m30s").
    def self.format_window_ms(ms : Int64) : String
      return "0s" if ms <= 0
      total_s = (ms.to_f64 / 1000.0)
      if total_s < 60.0
        s_i = total_s.round(0).to_i64
        (total_s - s_i).abs < 0.05 ? "#{s_i}s" : "#{total_s.round(1)}s"
      else
        mins = (total_s // 60).to_i64
        rem = (total_s - mins * 60).round(0).to_i64
        rem > 0 ? "#{mins}m#{rem}s" : "#{mins}m"
      end
    end
  end
end
