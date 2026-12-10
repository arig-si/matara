defmodule Matara.Accounts.UserPrincipal do
  @moduledoc false
  alias Matara.Access.Principal
  alias Matara.Input

  defstruct [:user_id]

  def to_principal(%__MODULE__{user_id: user_id}), do: %Principal{kind: "user", id: user_id}

  def from_principal(%Principal{kind: "user", id: id}) do
    case Input.parse_uuid(id) do
      {:ok, user_id} -> {:ok, %__MODULE__{user_id: user_id}}
      :error -> {:error, :invalid_user_id}
    end
  end

  def from_principal(%Principal{}), do: {:error, :not_user_principal}
end
