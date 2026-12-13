require "spec"
require "garnet-ui/testing"
require "garnet-text-harfbuzz"
require "harfbuzz/testing"
require "../src/garnet-ui-charts"

alias C = Garnet::UI::Charts

def chart_test_font : Garnet::Text::FontFamily
  font = Garnet::Text::HarfBuzzFont.new(Garnet::Content::FileSource.new(HarfBuzz::Testing::SANS))
  Garnet::Text::FontFamily.new([font.as(Garnet::Text::Font)])
end
