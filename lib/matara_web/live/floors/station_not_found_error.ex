defmodule MataraWeb.Floors.StationNotFoundError do
  @moduledoc false
  defexception message: "Station unavailable", plug_status: 404
end
