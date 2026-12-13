defmodule MataraWeb.RuntimeApi.V1.RunnerJSON do
  use MataraWeb, :verified_routes

  alias MataraWeb.WorkJson

  def work_item(%{view: view, id: id}) do
    attachments = Enum.map(view.attachments, &attachment(&1, id))
    %{data: %{WorkJson.runner_work_item(view) | attachments: attachments}}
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
