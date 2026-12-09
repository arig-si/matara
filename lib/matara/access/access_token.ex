defmodule Matara.Access.AccessToken do
  use Matara.Schema

  schema "access_tokens" do
    field :digest, :binary, redact: true
    field :principal, :string
  end
end
