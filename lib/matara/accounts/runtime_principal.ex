defmodule Matara.Accounts.RuntimePrincipal do
  @moduledoc false
  alias Matara.Access.Principal

  defstruct []

  def to_principal(%__MODULE__{}), do: %Principal{kind: "runtime", id: ""}

  def from_principal(%Principal{kind: "runtime", id: ""}), do: {:ok, %__MODULE__{}}
  def from_principal(%Principal{kind: "runtime"}), do: {:error, :invalid_runtime_principal}
  def from_principal(%Principal{}), do: {:error, :not_runtime_principal}
end
