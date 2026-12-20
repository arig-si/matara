defmodule MataraWeb.WorkerApi.V1.SpendJSON do
  alias MataraWeb.Shared.Views.WorkItem

  def spend(%{item: item, run: run, amount: amount}) do
    receipt =
      item
      |> WorkItem.summary(run)
      |> Map.merge(%{filed: amount != 0, amount_nano: amount, spend_report_id: nil})

    %{data: receipt}
  end
end
