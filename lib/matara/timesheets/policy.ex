defmodule Matara.Timesheets.Policy do
  @moduledoc false
  @behaviour Bodyguard.Policy

  alias Matara.Access.Scope

  @impl true
  def authorize(:write, %Scope{kind: :system}, _params), do: true
  def authorize(:write, _scope, _params), do: forbidden("Only Matara can write Timesheets.")

  def authorize(:read, %Scope{kind: :user}, _params), do: true
  def authorize(:read, _scope, _params), do: forbidden("Only a user can read Timesheets.")

  defp forbidden(message), do: {:error, {:forbidden, message}}
end
