defmodule MataraWeb.Work.WorkOrderLive.Data.Stops do
  @moduledoc false

  def of_customer_asks(source) do
    for %{wait: true, asked_to: %{kind: "user"}} = ask <- source.asks, into: %{} do
      {ask.id, %{item_id: ask.asking_item_id, open?: ask.state == "open"}}
    end
  end
end
