defmodule Matara.Work.Events.Attachment do
  @moduledoc false

  use Ecto.Schema

  @primary_key false
  embedded_schema do
    field :label, :string
    field :url, :string
    field :file_sha256, :string
  end
end
