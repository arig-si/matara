defmodule MataraWeb.WorkerApi.V1.SpendJSON do
  alias MataraWeb.WorkJson

  def spend(%{item: item, run: run, amount: amount}) do
    receipt =
      item
      |> WorkJson.work_item(run)
      |> Map.merge(%{filed: amount != 0, amount_nano: amount, spend_report_id: nil})

    %{data: receipt}
  end
end
