defmodule MataraWeb.Floors.StationNotFoundError do
  defexception message: "Station unavailable", plug_status: 404
end
