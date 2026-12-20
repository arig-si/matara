defmodule MataraWeb.Shared.Views.Body do
  @moduledoc """
  The wire form of a text: its body, or nil.
  """

  def body(%{body: body}), do: body
  def body(_text), do: nil
end
