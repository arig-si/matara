defmodule MataraWeb.Shared.Views.Loaded do
  @moduledoc """
  The value of an Ecto association, or nil while it is not loaded.
  """

  def loaded(%Ecto.Association.NotLoaded{}), do: nil
  def loaded(value), do: value
end
