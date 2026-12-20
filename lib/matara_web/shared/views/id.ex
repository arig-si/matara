defmodule MataraWeb.Shared.Views.Id do
  @moduledoc """
  The wire form of an id: its prefixed string, or nil.
  """

  def id(nil), do: nil
  def id(id), do: to_string(id)
end
