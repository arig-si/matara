defmodule MataraWeb.WorkOrderPage.Slice.Request do
  @moduledoc false

  def build(%{root_request: text}), do: %{text: text}
end
