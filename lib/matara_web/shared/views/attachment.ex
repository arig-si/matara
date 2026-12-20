defmodule MataraWeb.Shared.Views.Attachment do
  @moduledoc """
  The wire shape of the attachments of a Work Item.
  """

  import MataraWeb.Shared.Views.Loaded

  def of_item(item, kind, attempt) do
    for attachment <- loaded(item.attachments) || [],
        attachment.kind == kind and attachment.attempt == attempt do
      if attachment.file_sha256,
        do: %{label: attachment.label, file_sha256: attachment.file_sha256},
        else: %{label: attachment.label, url: attachment.url}
    end
  end
end
