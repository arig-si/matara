defmodule ACP2.SupportMarker do
  @moduledoc false
  use Ecto.Type

  def type, do: :map

  def cast(%{} = marker), do: {:ok, marker}
  def cast(_unsupported), do: {:ok, nil}

  def load(marker), do: {:ok, marker}
  def dump(marker), do: {:ok, marker}
end
