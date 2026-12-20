defmodule Matara.Work.Events.Attachment do
  @moduledoc false

  use Matara.Schema, :event

  embedded_schema do
    field :label, :string
    field :url, :string
    field :file_sha256, :string
  end
end
