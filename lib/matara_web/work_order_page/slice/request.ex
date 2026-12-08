defmodule MataraWeb.WorkOrderPage.Slice.Request do
  @moduledoc false

  def build(%{root: root}) do
    %{text: root && root.request, understanding: root && root.commitment}
  end
end
