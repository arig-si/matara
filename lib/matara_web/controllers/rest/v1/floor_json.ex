defmodule MataraWeb.Rest.V1.FloorJSON do
  import MataraWeb.Rest.ViewHelpers

  def index(%{page: page}), do: as_page(page)
  def show(%{floor: floor}), do: as_data(floor)
end
