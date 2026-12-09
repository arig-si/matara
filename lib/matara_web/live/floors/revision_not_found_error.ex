defmodule MataraWeb.Floors.RevisionNotFoundError do
  defexception message: "Revision unavailable", plug_status: 404
end
