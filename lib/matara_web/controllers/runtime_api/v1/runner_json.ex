defmodule MataraWeb.RuntimeApi.V1.RunnerJSON do
  use MataraWeb, :verified_routes

  def work_item(%{view: view}) do
    data =
      view
      |> Map.delete(:unread)
      |> Map.merge(%{
        work_item_id: to_string(view.work_item_id),
        work_order_id: to_string(view.work_order_id),
        pending: view.unread,
        attachments: Enum.map(view.attachments, &attachment/1)
      })

    %{data: data}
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
