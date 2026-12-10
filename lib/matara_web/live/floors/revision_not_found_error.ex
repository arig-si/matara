defmodule MataraWeb.Floors.RevisionNotFoundError do
  @moduledoc false
  defexception message: "Revision unavailable", plug_status: 404
end
