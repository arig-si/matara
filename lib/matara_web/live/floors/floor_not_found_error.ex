defmodule MataraWeb.Floors.FloorNotFoundError do
  defexception message: "Floor unavailable", plug_status: 404
end
