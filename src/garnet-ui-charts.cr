require "garnet-ui"

module Garnet::UI::Charts
  alias L = Garnet::Layout
  alias P = Garnet::Vector::Path
  alias Stroke = Garnet::Vector::Stroke
end

require "./garnet-ui-charts/palette"
require "./garnet-ui-charts/hover_popover"
require "./garnet-ui-charts/pinned_table"
require "./garnet-ui-charts/overview_strip"
require "./garnet-ui-charts/flame_timeline"
require "./garnet-ui-charts/time_series"
require "./garnet-ui-charts/heatmap"
require "./garnet-ui-charts/stacked_bar"
require "./garnet-ui-charts/histogram"
require "./garnet-ui-charts/swimlane"
require "./garnet-ui-charts/topology_grid"
require "./garnet-ui-charts/metric_card"
