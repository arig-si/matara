defmodule MataraWeb.Work.WorkOrderLive.Data.Attachment do
  @moduledoc false

  use MataraWeb, :verified_routes

  def link(%{"url" => url} = attachment, _floor) when is_binary(url),
    do: %{label: attachment["label"], href: url}

  def link(%{"file_sha256" => sha} = attachment, floor),
    do: %{label: attachment["label"], href: ~p"/floors/#{floor.id}/files/#{sha}"}
end
