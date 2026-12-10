defmodule Matara.Access.AccessToken do
  use Matara.Schema

  alias Matara.Access.Principal

  schema "access_tokens" do
    field :digest, :binary, redact: true
    field :token, :string, virtual: true, redact: true
    field :principal, Principal
  end
end
