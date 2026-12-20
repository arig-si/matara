defmodule MataraWeb.RuntimeApi.V1.RunnerJSON do
  use MataraWeb, :verified_routes

  alias MataraWeb.Shared.Views.Runner

  def work_item(%{view: view}) do
    attachments = Enum.map(view.attachments, &attachment/1)
    %{data: %{Runner.work_item(view) | attachments: attachments}}
  end

  defp attachment(%{label: label, file: file}) do
    file
    |> Map.put(:label, label)
    |> Map.put(:url, ~p"/worker/v1/attachments/#{file.sha256}")
  end

  defp attachment(%{label: label, url: url}) do
    %{label: label, url: url, size: nil, sha256: nil, media_type: nil}
  end
end
