defmodule MataraWeb.Rest.V1.RunnerJSON do
  use MataraWeb, :verified_routes

  alias MataraWeb.WorkJson

  def show(%{view: view, id: id}) do
    attachments = Enum.map(view.attachments, &attachment(&1, id))
    %{data: %{WorkJson.agent_view(view) | attachments: attachments}}
  end

  def inbox(%{inbox: inbox}) do
    entries = Enum.map(inbox.entries, &%{seq: &1.position, text: &1.text})
    %{data: %{inbox | entries: entries}}
  end

  def runner(%{runner: runner}), do: %{data: WorkJson.runner(runner)}

  def spend(%{item: item, run: run, amount: amount}) do
    receipt =
      item
      |> WorkJson.work_item(run)
      |> Map.merge(%{filed: amount != 0, amount_nano: amount, spend_report_id: nil})

    %{data: receipt}
  end

  defp attachment(%{label: label, file: file}, id) do
    file
    |> Map.put(:label, label)
    |> Map.put(:url, ~p"/rest/v1/items/#{id}/attachments/#{file.sha256}")
  end

  defp attachment(%{label: label, url: url}, _id) do
    %{label: label, url: url, size: nil, sha256: nil, media_type: nil}
  end
end
