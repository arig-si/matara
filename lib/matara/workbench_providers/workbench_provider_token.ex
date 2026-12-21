defmodule Matara.WorkbenchProviders.WorkbenchProviderToken do
  @moduledoc false
  use Matara.OpenApi

  alias Matara.Access.AccessToken
  alias OpenApiSpex.Schema

  @primary_key false
  embedded_schema do
    field :id, Ecto.UUID
    field :name, :string
    field :issued_at, :utc_datetime_usec
    field :token, :string, redact: true
  end

  open_api_property(key: :id, schema: uuid())
  open_api_property(key: :name, schema: required_text(200))
  open_api_property(key: :issued_at, schema: timestamp())

  open_api_property(
    key: :token,
    schema: %Schema{type: :string, description: "Bearer credential returned only on issue."}
  )

  open_api_schema(
    title: "WorkbenchProviderToken",
    description: "A named credential an Owner issues to a Workbench Provider.",
    properties: [:id, :name, :issued_at],
    required: [:id, :name, :issued_at]
  )

  open_api_schema(
    title: "IssuedWorkbenchProviderToken",
    description: "A Workbench Provider Token as its issue returns it, with its bearer.",
    properties: [:id, :name, :issued_at, :token],
    required: [:id, :name, :issued_at, :token]
  )

  def from_access_token(%AccessToken{} = token),
    do: %__MODULE__{
      id: token.id,
      name: token.name,
      issued_at: AccessToken.issued_at(token),
      token: token.token
    }
end
