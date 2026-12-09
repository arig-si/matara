defmodule MataraWeb.Floors.FloorLive.Data.Summary do
  @moduledoc false

  def build(overview) do
    %{
      name: overview.name,
      default_revision_number: overview.default_revision_number,
      revisions: overview.revision_count,
      stations: overview.station_count,
      open: overview.open,
      needs_you: overview.needs_you
    }
  end
end
