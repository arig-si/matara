defmodule MataraWeb.Work.WorkOrderLive.Data.Request do
  @moduledoc false

  def build(%{root: root} = source) do
    %{
      text: root && root.request,
      understanding: root && root.commitment,
      rounds: for(%{reply: %{}} = round <- source.push_backs, do: round)
    }
  end
end
