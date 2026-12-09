defmodule MataraWeb.Floors.FloorLive.Data.Switch do
  @moduledoc false

  def build(floor_id, default_number, selected, tabs) do
    %{
      floor_id: floor_id,
      selected: selected,
      more?: tabs.more?,
      items:
        for tab <- Enum.sort_by(tabs.data, & &1.number, :desc) do
          %{number: tab.number, frozen?: tab.frozen, default?: tab.number == default_number}
        end
    }
  end
end
