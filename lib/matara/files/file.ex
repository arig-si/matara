defmodule Matara.Files.File do
  @moduledoc false
  use Matara.Schema

  @type t :: %__MODULE__{}

  @digest_format ~r/\A[a-f0-9]{64}\z/

  schema "files" do
    field :sha256, :string
    field :media_type, :string
    field :size, :integer
  end

  @doc "Pattern of a SHA-256 digest as stored."
  def digest_format, do: @digest_format

  def digest?(sha256), do: is_binary(sha256) and Regex.match?(@digest_format, sha256)
end
