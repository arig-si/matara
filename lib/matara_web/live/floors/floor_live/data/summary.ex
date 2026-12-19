defmodule MataraWeb.Floors.FloorLive.Data.Summary do
  @moduledoc false

  def build(overview) do
    %{
      default_revision_number: overview.default_revision_number,
      revisions: overview.revision_count,
      stations: overview.station_count,
      open: overview.open
    }
  end
end
