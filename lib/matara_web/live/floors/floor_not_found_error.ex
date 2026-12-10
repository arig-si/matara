defmodule MataraWeb.Floors.FloorNotFoundError do
  @moduledoc false
  defexception message: "Floor unavailable", plug_status: 404
end
