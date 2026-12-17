defmodule MataraWeb.Work.WorkOrderLive.Data.PushedBack do
  @moduledoc false

  def open(%{push_backs: rounds}), do: rounds |> List.last() |> open_round()

  defp open_round(%{reply: nil} = round), do: round
  defp open_round(_round), do: nil
end
