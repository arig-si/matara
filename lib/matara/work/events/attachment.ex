defmodule Matara.Work.Events.Attachment do
  @moduledoc """
  A reference an event carries to something attached to a Work Item: a File of
  the Floor by its SHA-256 digest, or a URL, each with a label. An event never
  carries the File's content.
  """

  use Ecto.Schema

  @primary_key false
  embedded_schema do
    field :label, :string
    field :url, :string
    field :file_sha256, :string
  end
end
