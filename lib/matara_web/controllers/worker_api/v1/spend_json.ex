defmodule MataraWeb.WorkerApi.V1.SpendJSON do
  alias Matara.OpenApiSchema.WorkItemResponse
  alias MataraWeb.Rest.V1.ItemJSON

  def spend(%{item: item, status: status, amount: amount}) do
    receipt =
      {item, status}
      |> ItemJSON.with_status(WorkItemResponse)
      |> Map.merge(%{"filed" => amount != 0, "amount_nano" => amount, "spend_report_id" => nil})

    %{data: receipt}
  end
end
