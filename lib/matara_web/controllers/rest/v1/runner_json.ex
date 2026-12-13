defmodule MataraWeb.Rest.V1.RunnerJSON do
  alias MataraWeb.WorkJson

  def inbox(%{inbox: inbox}) do
    entries = Enum.map(inbox.entries, &%{seq: &1.position, text: &1.text})
    %{data: %{inbox | entries: entries}}
  end

  def spend(%{item: item, run: run, amount: amount}) do
    receipt =
      item
      |> WorkJson.work_item(run)
      |> Map.merge(%{filed: amount != 0, amount_nano: amount, spend_report_id: nil})

    %{data: receipt}
  end
end
